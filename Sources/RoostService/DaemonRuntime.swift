import Dispatch
import Foundation
import RoostCore
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Portable daemon runtime: the 5 s tick loop, subscriber pushes, lid handling,
/// SIGTERM shutdown, and startup sequencing. macOS sensor and launchd wiring
/// lives in the adapters phase; tests drive `tick()` with a fake clock.
public final class DaemonRuntime: @unchecked Sendable {
    private let store: any SessionStore
    private let layout: MachineLayout
    private let socketPath: String
    private let clock: any SessionClock
    private let sensors: any SensorSource
    private let flag: any FlagBackend
    private let sleep: any SleepBackend
    private let displaySleeper: any DisplaySleeper
    private let notifier: (any FallbackNotifier)?
    private let waiter: any AckWaiter
    private let policyLoader: @Sendable () -> PolicyLoad
    private let logger: any ServiceLogger
    private let delay: any TransactionDelay
    private let tickInterval: TimeInterval
    private let debounceInterval: TimeInterval

    let dispatcher: Dispatcher
    let acks: AckRegistry
    let history: DischargeHistory
    let problemBox: ProblemBox
    let sleepRetry: SleepRetryController
    public var terminator: @Sendable () -> Void

    private let work = DispatchQueue(label: "roost.runtime")
    private var engine = Engine.State()
    private var lastLid: LidState?
    private var clearFailedSticky = false
    private var lastProblemCode: String?
    private var server: UnixSocketServer?
    private var timer: DispatchSourceTimer?
    private var debounce: DispatchWorkItem?
    private var running = false

    public init(
        store: any SessionStore,
        layout: MachineLayout,
        socketPath: String? = nil,
        clock: any SessionClock = SystemClock(),
        sensors: any SensorSource,
        flag: any FlagBackend,
        sleep: any SleepBackend,
        displaySleeper: any DisplaySleeper,
        notifier: (any FallbackNotifier)? = nil,
        sshSessions: any SSHSessionSource,
        hostResolver: any HostResolver = PassthroughHostResolver(),
        policyLoader: (@Sendable () -> PolicyLoad)? = nil,
        logger: any ServiceLogger = NullServiceLogger(),
        daemonVersion: String = "0.1.0",
        peerGate: PeerGate? = nil,
        acks: AckRegistry = AckRegistry(),
        ackWaiter: (any AckWaiter)? = nil,
        history: DischargeHistory = DischargeHistory(),
        problemBox: ProblemBox = ProblemBox(),
        delay: any TransactionDelay = SystemTransactionDelay(),
        tickInterval: TimeInterval = 5,
        debounceInterval: TimeInterval = 0.25,
        terminator: (@Sendable () -> Void)? = nil
    ) {
        self.store = store
        self.layout = layout
        self.socketPath = socketPath ?? layout.socketURL.path
        self.clock = clock
        self.sensors = sensors
        self.flag = flag
        self.sleep = sleep
        self.displaySleeper = displaySleeper
        self.notifier = notifier
        self.acks = acks
        self.waiter = ackWaiter ?? acks
        let loader: @Sendable () -> PolicyLoad =
            policyLoader ?? { PolicyFile.load(from: layout.policyURL) }
        self.policyLoader = loader
        self.logger = logger
        self.delay = delay
        self.tickInterval = tickInterval
        self.debounceInterval = debounceInterval
        self.history = history
        self.problemBox = problemBox
        self.sleepRetry = SleepRetryController(
            store: store, clock: clock, sensors: sensors, sleep: sleep)
        self.dispatcher = Dispatcher(
            store: store,
            clock: clock,
            sensors: sensors,
            flag: flag,
            sleep: sleep,
            notifier: notifier,
            acks: acks,
            sshSessions: sshSessions,
            hostResolver: hostResolver,
            policyLoader: loader,
            history: history,
            problemBox: problemBox,
            logger: logger,
            daemonVersion: daemonVersion,
            peerGate: peerGate
        )
        self.terminator = terminator ?? { exit(0) }
    }

    /// Directories, lock, recovery, then listen. Seeds the engine silently.
    public func start() throws {
        try work.sync {
            guard !running else { return }
            try ensureDirectories()
            let recovery = Recovery(
                store: store, sensors: sensors, flag: flag, endTransaction: makeEnd())
            let report = try recovery.run()
            logger.info("recovery: \(report.action)")
            seedEngine()
            let server = UnixSocketServer(path: socketPath) {
                [weak self] request, peer, connection in
                self?.dispatcher.handle(request, peer: peer, connection: connection)
            }
            try server.start()
            self.server = server
            sensors.setOnChange { [weak self] in self?.sensorChanged() }
            sleep.setOnWillSleep { [weak self] in self?.powerEvent(willSleep: true) }
            sleep.setOnHasPoweredOn { [weak self] in self?.powerEvent(willSleep: false) }
            let timer = DispatchSource.makeTimerSource(queue: work)
            timer.schedule(deadline: .now() + tickInterval, repeating: tickInterval)
            timer.setEventHandler { [weak self] in self?.tickLocked() }
            timer.resume()
            self.timer = timer
            running = true
            tickLocked()
        }
    }

    public func stop() {
        work.sync { stopLocked() }
    }

    /// One 5 s-equivalent pass. Tests drive this directly under a fake clock.
    public func tick() {
        work.sync { tickLocked() }
    }

    /// SIGTERM path: ends an active session with `shutdown`/`never` on the 1 s
    /// budget, then runs the terminator (production: `exit(0)`).
    public func handleTermination() {
        work.sync {
            if let session = engine.session, session.status == .active {
                let transition = Engine.step(
                    state: engine,
                    readings: freshReadings(),
                    now: clock.now(),
                    event: .interrupt(
                        reason: .shutdown, policy: .never, generation: session.generation),
                    policy: policyLoader().policy
                )
                engine = transition.state
                for action in transition.actions {
                    if case .beginEnd(let reason, let policy) = action {
                        runEnd(
                            reason: reason, sleepPolicy: policy,
                            budget: EndingPolicy.urgentAckBudget)
                    }
                }
                writeHeartbeat(readings: freshReadings(), now: clock.now())
                writeStatus(readings: freshReadings(), now: clock.now())
                updateProblem(readings: freshReadings())
                dispatcher.pushState()
            } else if let ending = engine.session, ending.status == .ending {
                retryEnding()
            }
            stopLocked()
        }
        terminator()
    }

    private func stopLocked() {
        timer?.cancel()
        timer = nil
        debounce?.cancel()
        debounce = nil
        server?.stop()
        server = nil
        sensors.setOnChange(nil)
        sleep.setOnWillSleep(nil)
        sleep.setOnHasPoweredOn(nil)
        running = false
    }

    private func sensorChanged() {
        work.async { [weak self] in
            guard let self, self.running else { return }
            self.debounce?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.tickLocked() }
            self.debounce = item
            self.work.asyncAfter(deadline: .now() + self.debounceInterval, execute: item)
        }
    }

    private func powerEvent(willSleep: Bool) {
        work.async { [weak self] in
            guard let self, self.running else { return }
            if willSleep {
                try? self.sleepRetry.willSleep()
            } else {
                try? self.sleepRetry.hasPoweredOn()
            }
        }
    }

    private func tickLocked() {
        let now = clock.now()
        var readings = sensors.read()
        readings.flag = flag.read()
        history.append(
            continuous: now.continuous, percent: readings.batteryPercent, onAC: readings.onAC)
        history.prune(olderThan: now.continuous - 600)
        reconcile()
        let isActive = engine.session?.status == .active
        if isActive, readings.lid == .closed, lastLid == .open {
            displaySleeper.displaySleepNow()
            dispatcher.broadcast(event: Event(type: .lid))
        }
        lastLid = readings.lid
        if engine.session?.status == .active {
            let transition = Engine.step(
                state: engine, readings: readings, now: now, event: .tick,
                policy: policyLoader().policy
            )
            engine = transition.state
            for action in transition.actions {
                perform(action, readings: readings, now: now)
            }
        } else if engine.session?.status == .ending {
            retryEnding()
        }
        updateProblem(readings: freshReadings())
        writeHeartbeat(readings: readings, now: now)
        writeStatus(readings: readings, now: now)
        dispatcher.pushState()
    }

    private func perform(_ action: Engine.Action, readings: Readings, now: EngineTime) {
        switch action {
        case .warn(let warning):
            guard let session = engine.session else { return }
            let eventID = UUID().uuidString.lowercased()
            let warningFields: (String, Int?, Int?)
            switch warning {
            case .deadline:
                warningFields = ("deadline", nil, nil)
            case .batteryFloor(let current, let threshold):
                warningFields = (
                    "battery_floor", current,
                    threshold + policyLoader().policy.clamped().warnFloorGap
                )
            }
            dispatcher.broadcast(
                event: Event(
                    type: .warning, eventID: eventID, needAck: true,
                    warning: warningFields.0, batteryPercent: warningFields.1,
                    thresholdPercent: warningFields.2))
            if !waiter.waitForAck(eventID: eventID, timeout: EndingPolicy.notifyAckBudget) {
                if let notifier {
                    let remaining = session.deadlineContinuous - now.continuous
                    let note = Copy.warningNotification(
                        warning, endsAt: session.endsAt, secondsRemaining: remaining)
                    notifier.post(title: note.title, body: note.body, uid: session.ownerUID)
                }
                delay.wait(for: 1)
            }
            saveEngineSession()
        case .beginEnd(let reason, let policy):
            runEnd(reason: reason, sleepPolicy: policy, budget: endBudget(for: reason))
        case .arm, .emit, .refuse, .inactive:
            break
        }
    }

    private func endBudget(for reason: StopReason) -> TimeInterval {
        EndingPolicy.ackBudget(reasonCode: reason.reasonCode.rawValue)
    }

    private func runEnd(reason: StopReason, sleepPolicy: SleepPolicy, budget: TimeInterval) {
        guard let session = engine.session else { return }
        let preEnd: SessionRecord? = {
            guard let load = try? store.loadRecord(), case .valid(let record) = load else {
                return nil
            }
            return record.generation == session.generation ? record : nil
        }()
        let result: EndResult
        do {
            result = try makeEnd().run(
                generation: session.generation, reason: reason, sleepPolicy: sleepPolicy,
                ackBudget: budget)
        } catch {
            logger.warning("end transaction failed: \(error)")
            return
        }
        switch result {
        case .ended(let sleep, let requestError):
            if sleep == .requested, let pre = preEnd {
                var retry = pre
                retry.sleep = .requested
                sleepRetry.begin(record: retry, initialRequestSucceeded: requestError == nil)
            }
            let transition = Engine.step(
                state: engine, readings: freshReadings(), now: clock.now(),
                event: .endCompleted(generation: session.generation),
                policy: policyLoader().policy
            )
            engine = transition.state
            for action in transition.actions {
                if case .emit(.ended) = action {
                    dispatcher.broadcast(
                        event: Event(
                            type: .ended,
                            reasonCode: preEnd?.reasonCode ?? reason.reasonCode.rawValue,
                            reason: preEnd?.reason ?? Copy.stopReason(reason),
                            sleep: sleep.rawValue))
                }
            }
            engine.session = nil
            clearFailedSticky = false
        case .clearFailed:
            clearFailedSticky = true
        case .alreadyEnded, .noSession, .corruptRecord:
            engine.session = nil
        case .staleGeneration:
            break
        }
    }

    private func retryEnding() {
        guard let session = engine.session, session.status == .ending else { return }
        let record: SessionRecord? = {
            guard let load = try? store.loadRecord(), case .valid(let value) = load else {
                return nil
            }
            return value
        }()
        runEnd(
            reason: record.map(Self.reason(from:)) ?? engine.lastStopReason ?? .flagStateUnknown,
            sleepPolicy: record?.sleepPolicy ?? .auto,
            budget: 1
        )
    }

    private func reconcile() {
        guard let load = try? store.loadRecord() else { return }
        guard case .valid(let record) = load else {
            if case .missing = load { engine.session = nil }
            return
        }
        if let session = engine.session {
            guard session.generation != record.generation else { return }
            guard let adopted = record.makeSession() else {
                engine.session = nil
                return
            }
            var updated = adopted
            updated.deadlineWarningSent = record.deadlineWarningSent
            updated.floorWarningSent = record.floorWarningSent
            engine.session = updated
            engine.generation = record.generation
        } else {
            guard [.active, .arming].contains(record.status),
                let adopted = record.makeSession()
            else { return }
            var updated = adopted
            updated.deadlineWarningSent = record.deadlineWarningSent
            updated.floorWarningSent = record.floorWarningSent
            engine.session = updated
            engine.generation = record.generation
            emitStarted(session: updated)
        }
    }

    private func emitStarted(session: Session) {
        let eventID = UUID().uuidString.lowercased()
        dispatcher.broadcast(event: Event(type: .started, eventID: eventID, needAck: true))
        if !waiter.waitForAck(eventID: eventID, timeout: EndingPolicy.notifyAckBudget) {
            if let notifier {
                let note = Copy.startNotification(
                    endsAt: session.endsAt, floor: session.floorPercent, origin: session.origin)
                notifier.post(title: note.title, body: note.body, uid: session.ownerUID)
            }
            delay.wait(for: 1)
        }
    }

    private func seedEngine() {
        guard let load = try? store.loadRecord(), case .valid(let record) = load,
            let session = record.makeSession()
        else { return }
        var updated = session
        updated.deadlineWarningSent = record.deadlineWarningSent
        updated.floorWarningSent = record.floorWarningSent
        engine = Engine.State(generation: record.generation, session: updated)
        lastLid = sensors.read().lid
    }

    private func saveEngineSession() {
        guard let session = engine.session else { return }
        var merged = SessionRecord(session: session)
        try? store.withLock(timeout: 5) {
            guard case .valid(let current) = try store.loadRecord(),
                current.generation == session.generation
            else { return }
            merged.reasonCode = current.reasonCode
            merged.reason = current.reason
            merged.sleepPolicy = current.sleepPolicy
            merged.sleep = current.sleep
            try store.saveRecord(merged)
        }
    }

    private func updateProblem(readings: Readings) {
        let code: ProblemCode?
        if clearFailedSticky {
            code = .clearFailed
        } else {
            let load = (try? store.loadRecord()) ?? .missing
            let hasRecord: Bool = {
                if case .valid = load { return true }
                return false
            }()
            if !hasRecord, readings.flag == .on {
                code = .foreignFlag
            } else if readings.flag == .unknown {
                code = .flagUnknown
            } else {
                code = nil
            }
        }
        let snapshot = code.map(Self.problemSnapshot(for:))
        if snapshot?.code != lastProblemCode {
            lastProblemCode = snapshot?.code
            problemBox.set(snapshot)
            if snapshot != nil {
                dispatcher.broadcast(event: Event(type: .problem))
            }
        }
    }

    private func writeHeartbeat(readings: Readings, now: EngineTime) {
        let heartbeat = Heartbeat(
            pid: Int32(ProcessInfo.processInfo.processIdentifier),
            bootID: readings.bootID ?? "",
            wallEpoch: now.wall.timeIntervalSince1970,
            continuous: now.continuous,
            generation: engine.generation
        )
        try? store.writeHeartbeat(heartbeat)
    }

    private func writeStatus(readings: Readings, now: EngineTime) {
        let line: StatusLine
        if let session = engine.session, session.status != .ended {
            let remaining = Int(max(0, session.deadlineContinuous - now.continuous))
            let epoch = Int64(session.endsAt.timeIntervalSince1970)
            let kind: StatusKind =
                lastProblemCode != nil
                ? .problem
                : session.status == .ending ? .ending : .normal
            line = .on(remainingSeconds: remaining, endsAtEpoch: epoch, kind: kind)
        } else {
            line = .off
        }
        try? store.writeStatus(line)
    }

    private func ensureDirectories() throws {
        let manager = FileManager.default
        for directory in [layout.dbDirectoryURL, layout.runDirectoryURL] {
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: MachineLayout.directoryMode)])
        }
    }

    private func freshReadings() -> Readings {
        var readings = sensors.read()
        readings.flag = flag.read()
        return readings
    }

    private func makeEnd() -> EndTransaction {
        EndTransaction(
            store: store, clock: clock, sensors: sensors, flag: flag, sleep: sleep,
            notifier: notifier, events: self, ackWaiter: waiter, delay: delay)
    }

    static func problemSnapshot(for code: ProblemCode) -> ProblemSnapshot {
        switch code {
        case .foreignFlag:
            return ProblemSnapshot(
                code: code.rawValue,
                message: Copy.refusalMessage(.foreignFlag),
                hint: Copy.refusalHint(.foreignFlag))
        case .clearFailed:
            let text = Copy.clearFailedProblem()
            return ProblemSnapshot(code: code.rawValue, message: text.message, hint: text.hint)
        case .flagUnknown:
            return ProblemSnapshot(
                code: code.rawValue,
                message: Copy.refusalMessage(.flagStateUnknown),
                hint: Copy.refusalHint(.flagStateUnknown))
        case .policyMissing:
            let text = Copy.policyMissingProblem()
            return ProblemSnapshot(code: code.rawValue, message: text.message, hint: text.hint)
        }
    }

    static func reason(from record: SessionRecord) -> StopReason {
        switch record.reasonCode {
        case "deadline": .deadline
        case "battery_floor": .batteryFloor(record.floorPercent)
        case "battery_unreadable": .batteryUnreadable
        case "thermal_critical": .thermalCritical
        case "thermal_serious": .thermalSerious
        case "battery_too_hot": .batteryTooHot(0)
        case "stopped": .stopped(SessionOrigin(wireValue: record.origin) ?? .cli)
        case "rebooted": .rebooted
        case "shutdown": .shutdown
        case "logout": .logout
        case "external_flag_change": .externalFlagChange
        case "flag_state_unknown": .flagStateUnknown
        case "failsafe_recovery": .failsafeRecovery
        case "uninstall": .uninstall
        default: .flagStateUnknown
        }
    }
}

extension DaemonRuntime: EndingEventSink {
    public func emitEnding(_ event: EndingEvent) {
        dispatcher.broadcast(
            event: Event(
                type: .ending, eventID: event.eventID, needAck: event.needAck,
                reasonCode: event.reasonCode, reason: event.reason,
                sleepExpected: event.sleepExpected))
    }
}
