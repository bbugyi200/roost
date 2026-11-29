import Foundation
import RoostCore
import RoostIPC
import RoostTestSupport
import Testing

@testable import RoostService

/// Dispatcher and DaemonRuntime against a real Unix socket in a temp dir, with
/// fakes behind the dispatcher.
struct ServerTests {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func subscriberReceivesTicksWhileOtherOpsProceed() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let collector = EventCollector()
        DispatchQueue.global().async {
            try? harness.client.stream(
                Request(operation: .subscribe), at: harness.path
            ) { response in
                collector.append(response)
                return true
            }
        }
        #expect(poll { !collector.all.isEmpty })
        let started = try harness.client.exchange(onRequest(), at: harness.path)
        #expect(started.first?.error == nil)
        #expect(started.first?.state.active == true)
        for _ in 0..<4 { harness.dispatcher.pushState() }
        let status = try harness.client.exchange(Request(operation: .status), at: harness.path)
        #expect(status.first?.state.active == true)
        #expect(poll { collector.all.count >= 5 })
        #expect(collector.all.first?.event?.type == .state)
    }

    @Test func offRepliesBeforeTheEndCompletes() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        _ = try harness.client.exchange(onRequest(), at: harness.path)
        let response = try harness.client.exchange(Request(operation: .off), at: harness.path)
        #expect(response.first?.error == nil)
        #expect(response.first?.state.active == true)
        // The end transaction waits up to 3 s for an ack, so no row exists yet.
        #expect(try harness.store.readLog(limit: -1).isEmpty)
        // Let it finish to keep later tests isolated.
        _ = try harness.client.exchange(
            Request(operation: .ack, eventID: "never-acked"), at: harness.path)
    }

    @Test func ackEndsTheEndWaitEarly() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let started = try harness.client.exchange(onRequest(), at: harness.path)
        let sessionID = started.first?.state.session?.id
        #expect(sessionID != nil)
        let collector = EventCollector()
        DispatchQueue.global().async {
            try? harness.client.stream(
                Request(operation: .subscribe), at: harness.path
            ) { response in
                collector.append(response)
                return true
            }
        }
        #expect(poll { !collector.all.isEmpty })
        let off = try harness.client.exchange(Request(operation: .off), at: harness.path)
        #expect(off.first?.error == nil)
        var endingID: String?
        #expect(
            poll {
                endingID = endingEventID(in: collector)
                return endingID != nil
            })
        _ = try harness.client.exchange(
            Request(operation: .ack, eventID: endingID), at: harness.path)
        #expect(poll { !logRows(harness.store).isEmpty })
        #expect(poll { collector.all.contains { $0.event?.type == .ended } })
        let rows = logRows(harness.store)
        #expect(harness.notifier.notifications.isEmpty)
        #expect(rows.count == 1)
        #expect(rows.first?.id == sessionID)
        #expect(rows.first?.reasonCode == "stopped")
        #expect(rows.first?.origin == "cli")
        let ending = collector.all.first { $0.event?.type == .ending }?.event
        let ended = collector.all.first { $0.event?.type == .ended }?.event
        #expect(ending?.reasonCode == "stopped")
        #expect(ending?.reason == "Stopped from the command line.")
        #expect(ending?.sleepExpected == false)
        #expect(ended?.reasonCode == "stopped")
        #expect(ended?.sleep == "skipped_lid_open")
    }

    @Test func noAckTriggersExactlyOneFallback() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        _ = try harness.client.exchange(onRequest(), at: harness.path)
        let begin = Date()
        _ = try harness.client.exchange(Request(operation: .off), at: harness.path)
        #expect(poll(timeout: 15) { !logRows(harness.store).isEmpty })
        let rows = logRows(harness.store)
        #expect(rows.count == 1)
        #expect(harness.notifier.notifications.count == 1)
        #expect(harness.notifier.notifications.first?.title == "Roost is off")
        #expect(Date().timeIntervalSince(begin) >= 2.5)
    }

    @Test func unauthorizedPeersGetUnauthorizedForEveryOp() throws {
        let harness = try Harness(startDate: startDate, gate: .denyAll)
        defer { harness.stop() }
        for operation in [Operation.status, .on, .extend, .off, .log, .subscribe, .ack] {
            let response = try harness.client.exchange(
                Request(operation: operation), at: harness.path)
            #expect(response.first?.error?.code == .unauthorized, "\(operation)")
        }
    }

    @Test func rootOnlyFieldsAreRejectedForNonRootPeers() throws {
        // The gate admits the test runner, which is not root.
        let harness = try Harness(startDate: startDate, gate: .allowAll)
        defer { harness.stop() }
        let response = try harness.client.exchange(
            Request(operation: .off, sleep: .never, reason: "uninstall"), at: harness.path)
        let isRoot = ProcessInfo.processInfo.userName == "root"
        let expectedCode: ErrorCode = isRoot ? .inactive : .unauthorized
        #expect(response.first?.error?.code == expectedCode)
        let plainOff = try harness.client.exchange(
            Request(operation: .off), at: harness.path)
        #expect(plainOff.first?.error?.code == .inactive)
    }

    @Test func onResolvesSSHOriginThroughTheHostResolver() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        harness.resolver.map("10.8.0.2", to: "athena")
        _ = try harness.client.exchange(onRequest(origin: "ssh{10.8.0.2}"), at: harness.path)
        guard case .valid(let record) = try harness.store.loadRecord() else {
            Issue.record("expected an active record")
            return
        }
        #expect(record.origin == "ssh{athena}")
    }

    @Test func extendAppliesTheCapAnchoredAtStart() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        _ = try harness.client.exchange(onRequest(duration: 7200), at: harness.path)
        let extended = try harness.client.exchange(
            Request(operation: .extend, extensionSeconds: 3600), at: harness.path)
        #expect(extended.first?.error == nil)
        #expect(extended.first?.state.session?.remainingSeconds == 10_800)
        let capped = try harness.client.exchange(
            Request(operation: .extend, extensionSeconds: 36_000), at: harness.path)
        #expect(capped.first?.error == nil)
        // Maximum deadline is 8 h anchored at start (continuous 100 -> 28 900).
        #expect(capped.first?.state.session?.remainingSeconds == 28_800)
        let refused = try harness.client.exchange(
            Request(operation: .extend, extensionSeconds: 60), at: harness.path)
        #expect(refused.first?.error?.code == .policyMaximum)
    }

    @Test func offWithoutASessionIsInactive() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let response = try harness.client.exchange(Request(operation: .off), at: harness.path)
        #expect(response.first?.error?.code == .inactive)
    }

    @Test func logRowsCarryTheAdditiveV1Fields() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let started = try harness.client.exchange(onRequest(), at: harness.path)
        let sessionID = started.first?.state.session?.id
        let off = try harness.client.exchange(Request(operation: .off), at: harness.path)
        #expect(off.first?.error == nil)
        #expect(poll(timeout: 15) { !logRows(harness.store).isEmpty })
        let rows = logRows(harness.store)
        #expect(rows.first?.id == sessionID)
        #expect(rows.first?.origin == "cli")
        #expect(rows.first?.reasonCode == "stopped")
        #expect(rows.first?.sleep == .skippedLidOpen)
        let log = try harness.client.exchange(Request(operation: .log), at: harness.path)
        let entry = log.first?.log?.first
        #expect(entry?.id == sessionID)
        #expect(entry?.reasonCode == "stopped")
        #expect(entry?.sleep == "skipped_lid_open")
        #expect(entry?.slept == false)
        let snapshot = try harness.client.exchange(Request(operation: .status), at: harness.path)
        #expect(snapshot.first?.state.last?.sleep == "skipped_lid_open")
        #expect(snapshot.first?.state.last?.slept == false)
    }

    @Test func foreignFlagSurfacesAsAProblem() throws {
        let harness = try Harness(startDate: startDate, flag: .on)
        defer { harness.stop() }
        let runtime = makeRuntime(harness: harness)
        runtime.tick()
        let snapshot = harness.dispatcher.pushState()
        #expect(snapshot.problem?.code == "foreign_flag")
    }

    @Test func missingPolicySurfacesAsAProblem() throws {
        // The harness default loader reports a missing policy file.
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let snapshot = harness.dispatcher.pushState()
        #expect(snapshot.problem?.code == "policy_missing")
    }

    @Test func lidCloseDisplaySleepFiresOncePerTransition() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let runtime = makeRuntime(harness: harness, acknowledged: true)
        _ = try startSession(harness: harness)
        runtime.tick()
        #expect(harness.sleeper.calls == 0)
        harness.sensors.readings = readings(lid: .closed)
        runtime.tick()
        #expect(harness.sleeper.calls == 1)
        runtime.tick()
        #expect(harness.sleeper.calls == 1)
    }

    @Test func heartbeatAndStatusFollowTheFakeClock() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let runtime = makeRuntime(harness: harness, acknowledged: true)
        _ = try startSession(harness: harness)
        runtime.tick()
        guard case .valid(let heartbeat) = try harness.store.readHeartbeat() else {
            Issue.record("expected a heartbeat")
            return
        }
        #expect(heartbeat.continuous == 100)
        #expect(heartbeat.wallEpoch == startDate.timeIntervalSince1970)
        #expect(heartbeat.generation == 1)
        guard case .on(let remaining, let epoch, let kind) = try harness.store.readStatus() else {
            Issue.record("expected an on status line")
            return
        }
        #expect(remaining == 3600)
        #expect(epoch == Int64(startDate.addingTimeInterval(3600).timeIntervalSince1970))
        #expect(kind == .normal)
        harness.clock.advance(5)
        runtime.tick()
        guard case .valid(let second) = try harness.store.readHeartbeat() else {
            Issue.record("expected a second heartbeat")
            return
        }
        #expect(second.continuous == 105)
        guard case .on(let later, _, _) = try harness.store.readStatus() else {
            Issue.record("expected an on status line")
            return
        }
        #expect(later == 3595)
    }

    @Test func terminationEndsTheSessionAndStops() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let runtime = makeRuntime(harness: harness, acknowledged: true)
        _ = try startSession(harness: harness)
        runtime.tick()
        let terminated = FlagBox()
        runtime.terminator = { terminated.value = true }
        harness.sensors.readings = readings(lid: .closed)
        runtime.handleTermination()
        #expect(terminated.value)
        let rows = logRows(harness.store)
        #expect(!rows.isEmpty)
        #expect(rows.first?.reasonCode == "shutdown")
        #expect(rows.first?.sleep == .skippedPolicy)
        #expect(try harness.store.loadRecord() == .missing)
        #expect(try harness.store.readStatus() == .off)
    }

    @Test func startupRecoversListensAndServesState() throws {
        // Short root: sockaddr_un paths are capped at 108 bytes.
        let root = URL(
            fileURLWithPath: "/tmp/roost-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = MachineLayout(root: root)
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let runtime = DaemonRuntime(
            store: harness.store,
            layout: layout,
            clock: harness.clock,
            sensors: harness.sensors,
            flag: harness.flag,
            sleep: harness.sleep,
            displaySleeper: harness.sleeper,
            sshSessions: harness.ssh,
            policyLoader: { PolicyLoad(policy: Policy(), ownerUID: nil, missing: false) },
            peerGate: .allowAll,
            ackWaiter: FakeAckWaiter(acknowledges: true)
        )
        try runtime.start()
        defer { runtime.stop() }
        let permissions =
            (try FileManager.default.attributesOfItem(atPath: layout.socketURL.path)[
                .posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o666)
        let collector = EventCollector()
        // The harness client's 10 s read timeout outlasts the 5 s runtime tick.
        DispatchQueue.global().async {
            try? harness.client.stream(
                Request(operation: .subscribe), at: layout.socketURL.path
            ) { response in
                collector.append(response)
                return collector.all.count < 3
            }
        }
        // Wait for the initial state event, so the manual ticks below cannot race
        // ahead of the subscriber's connection.
        #expect(poll { !collector.all.isEmpty })
        _ = try startSession(harness: harness)
        for _ in 0..<2 { runtime.tick() }
        #expect(poll { collector.all.count >= 3 })
        #expect(collector.all.allSatisfy { $0.state.schemaVersion == 1 })
    }

    @Test func daemonBroadcastsWarningAndEndDetailsIncludingSleepExpectation() throws {
        let harness = try Harness(startDate: startDate)
        defer { harness.stop() }
        let socketPath = "/tmp/roost-details-\(UUID().uuidString).sock"
        let runtime = makeRuntime(harness: harness, acknowledged: true, socketPath: socketPath)
        try runtime.start()
        defer { runtime.stop() }

        let collector = EventCollector()
        DispatchQueue.global().async {
            try? harness.client.stream(Request(operation: .subscribe), at: socketPath) { response in
                collector.append(response)
                return true
            }
        }
        #expect(poll { !collector.all.isEmpty })

        _ = try startSession(harness: harness)
        harness.sensors.readings = Readings(
            batteryPercent: 25, onAC: false, packTemperatureC: 30,
            lid: .open, thermal: .nominal, flag: .on, consoleUID: 501, bootID: "boot-1")
        runtime.tick()
        #expect(
            poll {
                collector.all.contains { $0.event?.warning == "battery_floor" }
            })
        harness.sensors.readings = Readings(
            batteryPercent: 80, onAC: false, packTemperatureC: 30,
            lid: .open, thermal: .nominal, flag: .on, consoleUID: 501, bootID: "boot-1")
        harness.clock.advance(3000)
        runtime.tick()
        #expect(
            poll {
                collector.all.contains { $0.event?.warning == "deadline" }
            })
        let floorWarning = collector.all.first { $0.event?.warning == "battery_floor" }?.event
        #expect(floorWarning?.batteryPercent == 25)
        #expect(floorWarning?.thresholdPercent == 25)

        harness.clock.advance(600)
        runtime.tick()
        #expect(poll { collector.all.contains { $0.event?.type == .ended } })
        let openEnding = collector.all.first { $0.event?.type == .ending }?.event
        let openEnded = collector.all.first { $0.event?.type == .ended }?.event
        #expect(openEnding?.reasonCode == "deadline")
        #expect(openEnding?.reason == "Time is up.")
        #expect(openEnding?.sleepExpected == false)
        #expect(openEnded?.reasonCode == "deadline")
        #expect(openEnded?.sleep == "skipped_lid_open")

        harness.sensors.readings = Readings(
            batteryPercent: 80, onAC: false, packTemperatureC: 30,
            lid: .closed, thermal: .nominal, flag: .off, consoleUID: 501, bootID: "boot-1")
        _ = try startSession(harness: harness)
        runtime.tick()
        harness.clock.advance(3600)
        runtime.tick()
        #expect(
            poll {
                collector.all.contains {
                    $0.event?.type == .ending && $0.event?.sleepExpected == true
                }
            })
    }

    // MARK: - Helpers

    private func makeRuntime(
        harness: Harness, acknowledged: Bool = false, socketPath: String? = nil
    ) -> DaemonRuntime {
        DaemonRuntime(
            store: harness.store,
            layout: MachineLayout(rootPath: "/tmp/roost-unused-\(UUID().uuidString)"),
            socketPath: socketPath ?? "/tmp/roost-runtime-\(UUID().uuidString).sock",
            clock: harness.clock,
            sensors: harness.sensors,
            flag: harness.flag,
            sleep: harness.sleep,
            displaySleeper: harness.sleeper,
            notifier: harness.notifier,
            sshSessions: harness.ssh,
            hostResolver: harness.resolver,
            policyLoader: { PolicyLoad(policy: Policy(), ownerUID: nil, missing: false) },
            peerGate: .allowAll,
            acks: harness.acks,
            ackWaiter: FakeAckWaiter(acknowledges: acknowledged),
            history: harness.history,
            problemBox: harness.problemBox
        )
    }

    private func onRequest(duration: Int = 3600, origin: String = "cli") -> Request {
        Request(
            operation: .on, durationSeconds: duration, floorPercent: 20, origin: origin)
    }

    private func startSession(harness: Harness) throws -> Session {
        let transaction = StartTransaction(
            store: harness.store, clock: harness.clock, sensors: harness.sensors,
            flag: harness.flag, delay: NoTransactionDelay(), flagTimeout: 0.01,
            pollInterval: 0.001)
        return try transaction.run(
            PreflightRequest(
                duration: 3600, floorPercent: 20, ownerUID: 501, origin: .cli,
                now: harness.clock.now()),
            policy: Policy())
    }

    private func endingEventID(in collector: EventCollector) -> String? {
        for response in collector.all where response.event?.type == .ending {
            return response.event?.eventID
        }
        return nil
    }

    private func logRows(_ store: FakeStore) -> [LogRow] {
        (try? store.readLog(limit: -1)) ?? []
    }

    private func readings(
        battery: Int? = 80,
        onAC: Bool = false,
        lid: LidState = .open,
        flag: FlagState = .off
    ) -> Readings {
        Readings(
            batteryPercent: battery,
            onAC: onAC,
            charging: false,
            packTemperatureC: 30,
            lid: lid,
            thermal: .nominal,
            deskMode: nil,
            flag: flag,
            consoleUID: 501,
            bootID: "boot-1"
        )
    }

    private func poll(timeout: TimeInterval = 10, _ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return check()
    }
}

private final class Harness: @unchecked Sendable {
    let store = FakeStore()
    let clock: FakeClock
    let sensors: FakeSensors
    let flag: FakeFlag
    let sleep = FakeSleep()
    let notifier = FakeNotifier()
    let sleeper = FakeDisplaySleeper()
    let ssh = FakeSSHSessions()
    let resolver = FakeHostResolver()
    let logger = FakeLogger()
    let acks = AckRegistry()
    let history = DischargeHistory()
    let problemBox = ProblemBox()
    let dispatcher: Dispatcher
    let path: String
    let client = UnixSocketClient(readTimeout: 10)
    private let server: UnixSocketServer

    init(startDate: Date, gate: PeerGate? = nil, flag initialFlag: FlagState = .off) throws {
        clock = FakeClock(wall: startDate, continuous: 100)
        let initial = Readings(
            batteryPercent: 80,
            onAC: false,
            charging: false,
            packTemperatureC: 30,
            lid: .open,
            thermal: .nominal,
            deskMode: nil,
            flag: initialFlag,
            consoleUID: 501,
            bootID: "boot-1"
        )
        sensors = FakeSensors(initial)
        flag = FakeFlag(initialFlag)
        dispatcher = Dispatcher(
            store: store,
            clock: clock,
            sensors: sensors,
            flag: flag,
            sleep: sleep,
            notifier: notifier,
            acks: acks,
            sshSessions: ssh,
            hostResolver: resolver,
            policyLoader: { PolicyLoad(policy: Policy(), ownerUID: nil, missing: true) },
            history: history,
            problemBox: problemBox,
            logger: logger,
            peerGate: gate ?? .allowAll
        )
        path = "/tmp/roost-server-\(UUID().uuidString).sock"
        let dispatcherCopy = dispatcher
        server = UnixSocketServer(path: path) { request, peer, connection in
            dispatcherCopy.handle(request, peer: peer, connection: connection)
        }
        try server.start()
    }

    func stop() {
        server.stop()
    }
}

private final class FlagBox: @unchecked Sendable {
    var value = false
}

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Response] = []

    func append(_ response: Response) {
        lock.lock()
        responses.append(response)
        lock.unlock()
    }

    var all: [Response] {
        lock.lock()
        defer { lock.unlock() }
        return responses
    }
}
