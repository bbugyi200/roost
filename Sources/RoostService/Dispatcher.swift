import Dispatch
import Foundation
import RoostCore
import RoostIPC

/// Authorizes peers by uid. Root (0) or the policy owner may use every op;
/// everyone else gets `unauthorized`. The closure seam lets Linux tests inject
/// credentials without `SO_PEERCRED` games.
public struct PeerGate: Sendable {
    public var authorize: @Sendable (PeerCredentials) -> Bool

    public init(authorize: @escaping @Sendable (PeerCredentials) -> Bool) {
        self.authorize = authorize
    }

    public static func policyOwner(
        loader: @escaping @Sendable () -> PolicyLoad
    ) -> PeerGate {
        PeerGate { peer in
            guard peer.userID != 0 else { return true }
            guard let owner = loader().ownerUID else { return false }
            return peer.userID == owner
        }
    }

    public static var allowAll: PeerGate {
        PeerGate { _ in true }
    }

    public static var denyAll: PeerGate {
        PeerGate { _ in false }
    }
}

/// Sticky daemon-side problem (`clear_failed`) shared by the runtime and the
/// dispatcher snapshot.
public final class ProblemBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ProblemSnapshot?

    public init() {}

    public func set(_ problem: ProblemSnapshot?) {
        lock.lock()
        current = problem
        lock.unlock()
    }

    public func get() -> ProblemSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
}

/// Rolling 10-minute battery discharge samples feeding the floor projection.
public final class DischargeHistory: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [BatterySample] = []

    public init() {}

    public func append(continuous: TimeInterval, percent: Int?, onAC: Bool) {
        guard let percent else { return }
        lock.lock()
        samples.append(
            BatterySample(continuousTime: continuous, percentage: Double(percent), onAC: onAC))
        if samples.count > 1024 { samples.removeFirst(samples.count - 1024) }
        lock.unlock()
    }

    public func prune(olderThan cutoff: TimeInterval) {
        lock.lock()
        samples.removeAll { $0.continuousTime < cutoff }
        lock.unlock()
    }

    public func projection(
        floorPercent: Int, nowContinuous: TimeInterval, nowWall: Date
    ) -> ProjectionSnapshot? {
        lock.lock()
        let recent = samples
        lock.unlock()
        guard
            let floor = BatteryProjection.estimateFloor(
                samples: recent,
                floorPercent: Double(floorPercent),
                nowContinuous: nowContinuous,
                nowWall: nowWall
            )
        else { return nil }
        return ProjectionSnapshot(reason: floor.reason, at: RFC3339.string(from: floor.at))
    }
}

/// Peer-checked request dispatcher. Mutating ops and `status` go through one
/// serial queue; `ack` bypasses it so an end transaction waiting for an ack can
/// never deadlock.
public final class Dispatcher: @unchecked Sendable {
    private let store: any SessionStore
    private let clock: any SessionClock
    private let sensors: any SensorSource
    private let flag: any FlagBackend
    private let sleep: any SleepBackend
    private let notifier: (any FallbackNotifier)?
    private let acks: AckRegistry
    private let sshSessions: any SSHSessionSource
    private let hostResolver: any HostResolver
    private let policyLoader: @Sendable () -> PolicyLoad
    private let history: DischargeHistory
    private let problemBox: ProblemBox
    private let logger: any ServiceLogger
    private let daemonVersion: String
    private let peerGate: PeerGate
    private let endRunner: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let queue = DispatchQueue(label: "roost.dispatcher")
    private let subscribersLock = NSLock()
    private var subscribers: [ServerConnection] = []

    public init(
        store: any SessionStore,
        clock: any SessionClock,
        sensors: any SensorSource,
        flag: any FlagBackend,
        sleep: any SleepBackend,
        notifier: (any FallbackNotifier)? = nil,
        acks: AckRegistry = AckRegistry(),
        sshSessions: any SSHSessionSource,
        hostResolver: any HostResolver = PassthroughHostResolver(),
        policyLoader: (@Sendable () -> PolicyLoad)? = nil,
        history: DischargeHistory = DischargeHistory(),
        problemBox: ProblemBox = ProblemBox(),
        logger: any ServiceLogger = NullServiceLogger(),
        daemonVersion: String = "0.1.0",
        peerGate: PeerGate? = nil,
        endRunner: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil
    ) {
        self.store = store
        self.clock = clock
        self.sensors = sensors
        self.flag = flag
        self.sleep = sleep
        self.notifier = notifier
        self.acks = acks
        self.sshSessions = sshSessions
        self.hostResolver = hostResolver
        let loader =
            policyLoader ?? { PolicyLoad(policy: Policy().clamped(), ownerUID: nil, missing: true) }
        self.policyLoader = loader
        self.history = history
        self.problemBox = problemBox
        self.logger = logger
        self.daemonVersion = daemonVersion
        self.peerGate = peerGate ?? .policyOwner(loader: loader)
        self.endRunner =
            endRunner ?? { work in DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    /// Entry point for the socket server. Never blocks the op queue on `ack`.
    public func handle(
        _ request: Request, peer: PeerCredentials, connection: ServerConnection
    ) {
        guard peerGate.authorize(peer) else {
            logger.warning("unauthorized \(request.operation) from uid \(peer.userID)")
            let unauthorized = Copy.unauthorized()
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .unauthorized, message: unauthorized.message, hint: unauthorized.hint)
                ))
            return
        }
        if request.operation == .ack {
            if let eventID = request.eventID { acks.acknowledge(eventID) }
            connection.send(Response(id: request.id, state: currentSnapshot()))
            return
        }
        queue.sync {
            dispatch(request, peer: peer, connection: connection)
        }
    }

    /// Builds the current snapshot and pushes a `state` event to subscribers.
    @discardableResult
    public func pushState() -> StateSnapshot {
        let snapshot = currentSnapshot()
        broadcast(event: Event(type: .state), snapshot: snapshot)
        return snapshot
    }

    /// Broadcasts an event with the current snapshot to every subscriber.
    public func broadcast(event: Event) {
        broadcast(event: event, snapshot: currentSnapshot())
    }

    private func dispatch(_ request: Request, peer: PeerCredentials, connection: ServerConnection) {
        switch request.operation {
        case .status:
            connection.send(Response(id: request.id, state: currentSnapshot()))
        case .on:
            handleOn(request, peer: peer, connection: connection)
        case .extend:
            handleExtend(request, connection: connection)
        case .off:
            handleOff(request, peer: peer, connection: connection)
        case .log:
            handleLog(request, connection: connection)
        case .subscribe:
            connection.send(
                Response(id: request.id, state: currentSnapshot(), event: Event(type: .state)))
            addSubscriber(connection)
        case .ack:
            connection.send(Response(id: request.id, state: currentSnapshot()))
        }
    }

    private func handleOn(_ request: Request, peer: PeerCredentials, connection: ServerConnection) {
        let policy = policyLoader()
        let resolvedOrigin = resolveOrigin(request.origin)
        let preflight = PreflightRequest(
            duration: request.durationSeconds.map { TimeInterval($0) } ?? 7200,
            floorPercent: request.floorPercent ?? policy.policy.minFloor,
            ownerUID: peer.userID,
            origin: SessionOrigin(wireValue: resolvedOrigin) ?? .cli,
            now: clock.now()
        )
        let transaction = StartTransaction(store: store, clock: clock, sensors: sensors, flag: flag)
        do {
            _ = try transaction.run(preflight, policy: policy.policy)
            logger.info("session started by uid \(peer.userID) from \(resolvedOrigin)")
            connection.send(Response(id: request.id, state: currentSnapshot()))
        } catch let error as ServiceTransactionError {
            connection.send(
                Response(id: request.id, state: currentSnapshot(), error: ipcError(error)))
        } catch {
            logger.warning("start failed: \(error)")
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .internalError, message: String(describing: error),
                        hint: "Run `roost doctor`.")
                ))
        }
    }

    private func handleExtend(_ request: Request, connection: ServerConnection) {
        let amount = TimeInterval(request.extensionSeconds ?? 0)
        let load: RecordLoad
        do {
            load = try store.loadRecord()
        } catch {
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .internalError, message: String(describing: error),
                        hint: "Run `roost doctor`.")
                ))
            return
        }
        guard case .valid(let record) = load, let session = record.makeSession(),
            session.status == .active
        else {
            let inactive = Copy.inactiveSession()
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .inactive, message: inactive.message, hint: inactive.hint)))
            return
        }
        let state = Engine.State(generation: record.generation, session: session)
        let transition = Engine.step(
            state: state,
            readings: freshReadings(),
            now: clock.now(),
            event: .extend(seconds: amount, generation: record.generation),
            policy: policyLoader().policy
        )
        if let refusal = transition.actions.compactMap({ action -> Refusal? in
            if case .refuse(let refusal) = action { return refusal }
            return nil
        }).first {
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: refusal.ipcCode, message: refusal.message, hint: refusal.hint)
                ))
            return
        }
        guard let updated = transition.state.session, updated.status == .active,
            updated.deadlineContinuous > record.deadlineContinuous
        else {
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .internalError, message: "The session could not be extended.",
                        hint: "Run `roost status`.")
                ))
            return
        }
        var persisted = SessionRecord(session: updated)
        persisted.deadlineWarningSent = updated.deadlineWarningSent
        persisted.floorWarningSent = record.floorWarningSent
        persisted.bootID = record.bootID
        do {
            try store.withLock(timeout: 5) {
                guard case .valid(let current) = try store.loadRecord(),
                    current.generation == record.generation
                else {
                    throw ServiceTransactionError.staleGeneration(
                        expected: record.generation, actual: nil)
                }
                try store.saveRecord(persisted)
            }
            connection.send(Response(id: request.id, state: currentSnapshot()))
        } catch {
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .internalError, message: String(describing: error),
                        hint: "Run `roost doctor`.")
                ))
        }
    }

    private func handleOff(_ request: Request, peer: PeerCredentials, connection: ServerConnection)
    {
        if request.sleep == .never || request.reason == Self.uninstallReason {
            guard peer.userID == 0 else {
                let unauthorized = Copy.unauthorized()
                connection.send(
                    Response(
                        id: request.id,
                        state: currentSnapshot(),
                        error: IPCError(
                            code: .unauthorized, message: unauthorized.message,
                            hint: unauthorized.hint)
                    ))
                return
            }
        }
        let load = try? store.loadRecord()
        guard case .valid(let record) = load, record.makeSession() != nil else {
            let inactive = Copy.inactiveSession()
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .inactive, message: inactive.message, hint: inactive.hint)))
            return
        }
        let policy: SleepPolicy =
            switch request.sleep {
            case .now: .now
            case .never: .never
            default: .auto
            }
        let origin = SessionOrigin(wireValue: resolveOrigin(request.origin)) ?? .cli
        let reason: StopReason =
            request.reason == Self.uninstallReason ? .uninstall : .stopped(origin)
        // Reply with the ending snapshot before the end transaction runs.
        connection.send(Response(id: request.id, state: currentSnapshot()))
        let transaction = EndTransaction(
            store: store,
            clock: clock,
            sensors: sensors,
            flag: flag,
            sleep: sleep,
            notifier: notifier,
            events: DispatcherEndingSink(dispatch: self),
            ackWaiter: acks
        )
        let generation = record.generation
        endRunner { [weak self] in
            guard let self,
                let result = try? transaction.run(
                    generation: generation, reason: reason, sleepPolicy: policy),
                case .ended(let sleep, _) = result
            else { return }
            let row = (try? self.store.readLog(limit: -1))?.first {
                $0.id == record.id && $0.generation == generation
            }
            self.broadcast(
                event: Event(
                    type: .ended,
                    reasonCode: row?.reasonCode ?? reason.reasonCode.rawValue,
                    reason: row?.reason ?? Copy.stopReason(reason), sleep: sleep.rawValue))
        }
    }

    private func handleLog(_ request: Request, connection: ServerConnection) {
        let rows: [LogRow]
        do {
            rows = try store.readLog(limit: request.limit ?? -1)
        } catch {
            connection.send(
                Response(
                    id: request.id,
                    state: currentSnapshot(),
                    error: IPCError(
                        code: .internalError, message: String(describing: error),
                        hint: "Run `roost doctor`.")
                ))
            return
        }
        connection.send(
            Response(id: request.id, state: currentSnapshot(), log: rows.map(Self.logEntry)))
    }

    private func freshReadings() -> Readings {
        var readings = sensors.read()
        readings.flag = flag.read()
        return readings
    }

    private func resolveOrigin(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "cli" }
        guard raw.hasPrefix("ssh{"), raw.hasSuffix("}"), raw.count > 5 else { return raw }
        let inner = String(raw.dropFirst(4).dropLast())
        guard inner.contains(".") || inner.contains(":") else { return raw }
        return "ssh{\(hostResolver.resolve(inner))}"
    }

    private func currentSnapshot() -> StateSnapshot {
        let now = clock.now()
        let readings = freshReadings()
        let load = try? store.loadRecord()
        var session: SessionSnapshot?
        if case .valid(let record) = load ?? .missing, let value = record.makeSession(),
            record.status != .ended
        {
            let remaining = max(0, value.deadlineContinuous - now.continuous)
            session = SessionSnapshot(
                id: value.id,
                startedAt: RFC3339.string(from: value.startedAt),
                endsAt: RFC3339.string(from: value.endsAt),
                remainingSeconds: remaining,
                floorPercent: value.floorPercent,
                origin: value.origin.wireValue,
                maxEndsAt: RFC3339.string(
                    from: value.startedAt.addingTimeInterval(
                        value.maximumDeadlineContinuous - value.startedContinuous))
            )
        }
        let rows = (try? store.readLog(limit: 1)) ?? []
        let policy = policyLoader()
        var problem = problemBox.get()
        if problem == nil, policy.missing {
            let text = Copy.policyMissingProblem()
            problem = ProblemSnapshot(
                code: ProblemCode.policyMissing.rawValue, message: text.message, hint: text.hint)
        }
        return StateSnapshot(
            daemon: DaemonInfo(version: daemonVersion, reachable: true),
            active: session != nil,
            session: session,
            battery: BatterySnapshot(
                percent: readings.batteryPercent,
                onAC: readings.onAC,
                charging: readings.charging,
                temperatureC: readings.packTemperatureC
            ),
            lid: readings.lid.rawValue,
            thermal: readings.thermal.rawValue,
            projectedEnd: session.map {
                history.projection(
                    floorPercent: $0.floorPercent,
                    nowContinuous: now.continuous,
                    nowWall: now.wall)
            } ?? nil,
            sshSessions: sshSessions.sessions(),
            last: rows.first.map(Self.lastSnapshot),
            problem: problem
        )
    }

    private func addSubscriber(_ connection: ServerConnection) {
        subscribersLock.lock()
        subscribers.append(connection)
        subscribersLock.unlock()
    }

    private func broadcast(event: Event, snapshot: StateSnapshot) {
        subscribersLock.lock()
        let targets = subscribers
        subscribersLock.unlock()
        var live: [ServerConnection] = []
        live.reserveCapacity(targets.count)
        for target in targets {
            if target.isClosed { continue }
            if target.send(
                Response(id: UUID().uuidString.lowercased(), state: snapshot, event: event))
            {
                live.append(target)
            }
        }
        subscribersLock.lock()
        subscribers =
            live
            + subscribers.filter { candidate in
                !targets.contains { $0 === candidate }
            }
        subscribersLock.unlock()
    }

    private func ipcError(_ error: ServiceTransactionError) -> IPCError {
        switch error {
        case .refused(let refusal):
            return IPCError(code: refusal.ipcCode, message: refusal.message, hint: refusal.hint)
        case .internalError(let message):
            return IPCError(code: .internalError, message: message, hint: "Run `roost doctor`.")
        case .staleGeneration(let expected, let actual):
            return IPCError(
                code: .internalError,
                message:
                    "Session generation changed (expected \(expected), found \(actual.map(String.init) ?? "none")).",
                hint: "Run `roost status`."
            )
        }
    }

    static var uninstallReason: String { "uninstall" }

    static func logEntry(_ row: LogRow) -> SessionLogEntry {
        SessionLogEntry(
            startedAt: row.startedAt,
            endedAt: row.endedAt,
            reason: row.reason,
            slept: row.sleep == .confirmed,
            id: row.id,
            origin: row.origin,
            reasonCode: row.reasonCode,
            sleep: row.sleep.rawValue,
            wokeAt: row.wokeAt
        )
    }

    static func lastSnapshot(_ row: LogRow) -> LastSessionSnapshot {
        LastSessionSnapshot(
            startedAt: row.startedAt,
            endedAt: row.endedAt,
            reason: row.reason,
            slept: row.sleep == .confirmed,
            id: row.id,
            origin: row.origin,
            reasonCode: row.reasonCode,
            sleep: row.sleep.rawValue,
            wokeAt: row.wokeAt
        )
    }
}

public enum ProblemCode: String, Sendable {
    case foreignFlag = "foreign_flag"
    case clearFailed = "clear_failed"
    case flagUnknown = "flag_unknown"
    case policyMissing = "policy_missing"
}

extension Refusal {
    var ipcCode: ErrorCode {
        switch self {
        case .belowFloor: .belowFloor
        case .batteryUnreadable: .batteryUnreadable
        case .tooHot: .tooHot
        case .foreignFlag: .foreignFlag
        case .flagStateUnknown: .foreignFlag
        case .alreadyActive: .active
        case .policyMaximum: .policyMaximum
        case .durationTooShort: .policyMaximum
        case .floorOutOfRange: .policyMaximum
        }
    }
}

/// Resolves an IP to itself; the adapters phase adds caching reverse DNS.
public struct PassthroughHostResolver: HostResolver, Sendable {
    public init() {}
    public func resolve(_ ip: String) -> String { ip }
}

private final class DispatcherEndingSink: EndingEventSink, @unchecked Sendable {
    weak var dispatch: Dispatcher?

    init(dispatch: Dispatcher) {
        self.dispatch = dispatch
    }

    func emitEnding(_ event: EndingEvent) {
        dispatch?.broadcast(
            event: Event(
                type: .ending, eventID: event.eventID, needAck: event.needAck,
                reasonCode: event.reasonCode, reason: event.reason,
                sleepExpected: event.sleepExpected))
    }
}
