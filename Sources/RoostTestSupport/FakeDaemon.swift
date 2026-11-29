import Foundation
import RoostCore
import RoostIPC

public enum FakeDaemonScenario: Equatable, Sendable {
    case off
    case on
    case endingSoon
    case problem
    case problemState
    case sessionCycle
    case refusal(ErrorCode)
    case notInstalled

    public static func parse(_ name: String) -> FakeDaemonScenario? {
        switch name.lowercased() {
        case "off": return .off
        case "on": return .on
        case "ending-soon", "ending_soon": return .endingSoon
        case "problem": return .problem
        case "problem-state", "problem_state": return .problemState
        case "session-cycle", "session_cycle": return .sessionCycle
        case "not-installed", "not_installed": return .notInstalled
        default:
            guard let code = ErrorCode(rawValue: name.replacingOccurrences(of: "-", with: "_"))
            else {
                return nil
            }
            return .refusal(code)
        }
    }
}

/// A deterministic, in-process v1 endpoint. It can also serve requests over a Unix socket.
public final class FakeDaemon: @unchecked Sendable {
    private let lock = NSLock()
    private var scenario: FakeDaemonScenario
    private var snapshot: StateSnapshot
    private var eventScript: [Event]
    private var logEntries: [SessionLogEntry]
    private var server: UnixSocketServer?
    private var acknowledgedIDs: [String] = []
    private var acknowledgementObserver: (@Sendable (String) -> Void)?
    public var now: Date

    public init(
        scenario: FakeDaemonScenario = .off,
        events: [Event] = [],
        log: [SessionLogEntry] = [],
        snapshot: StateSnapshot? = nil,
        now: Date = Date()
    ) {
        self.scenario = scenario
        eventScript = events.isEmpty ? Self.defaultEvents(for: scenario) : events
        logEntries = log.isEmpty ? Self.defaultLog(for: scenario) : log
        self.snapshot = snapshot ?? Self.snapshot(for: scenario)
        self.now = now
    }

    public var acknowledgedEventIDs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return acknowledgedIDs
    }

    /// Calls `observer` with each event ID acknowledged over the socket, after it is recorded.
    public func observeAcknowledgements(_ observer: @escaping @Sendable (String) -> Void) {
        lock.lock()
        acknowledgementObserver = observer
        lock.unlock()
    }

    public func setScenario(_ newScenario: FakeDaemonScenario) {
        lock.lock()
        scenario = newScenario
        snapshot = Self.snapshot(for: newScenario)
        eventScript = Self.defaultEvents(for: newScenario)
        lock.unlock()
    }

    public func setEventScript(_ events: [Event]) {
        lock.lock()
        eventScript = events
        lock.unlock()
    }

    public func setLog(_ entriesNewestFirst: [SessionLogEntry]) {
        lock.lock()
        logEntries = entriesNewestFirst
        lock.unlock()
    }

    public func handle(_ request: Request) -> [Response] {
        lock.lock()
        defer { lock.unlock() }
        guard request.version == RoostIPC.version else {
            return [
                response(
                    request,
                    error: IPCError(
                        code: .version,
                        message: "Protocol version is not supported.",
                        hint: "Use a roost client that supports v1."
                    ))
            ]
        }
        switch scenario {
        case .notInstalled:
            snapshot.daemon.reachable = false
            return [response(request)]
        case .problem:
            return [
                response(
                    request,
                    error: IPCError(
                        code: .internalError, message: "The daemon is unavailable.",
                        hint: "Run `roost doctor`."))
            ]
        case .refusal(let code) where request.operation == .on:
            return [response(request, error: Self.error(for: code))]
        default:
            break
        }

        switch request.operation {
        case .status:
            return [response(request)]
        case .log:
            let count = max(request.limit ?? logEntries.count, 0)
            return [response(request, log: Array(logEntries.prefix(count)))]
        case .on:
            snapshot.active = true
            snapshot.daemon.reachable = true
            let seconds = request.durationSeconds ?? 7200
            let end = now.addingTimeInterval(TimeInterval(seconds))
            snapshot.session = SessionSnapshot(
                id: "fake-session",
                startedAt: Self.isoString(now),
                endsAt: Self.isoString(end),
                remainingSeconds: Double(seconds),
                floorPercent: request.floorPercent ?? 20,
                origin: request.origin ?? "cli",
                maxEndsAt: Self.isoString(now.addingTimeInterval(8 * 3600))
            )
            return [response(request)]
        case .extend:
            if var session = snapshot.session, let amount = request.extensionSeconds {
                session.remainingSeconds += Double(amount)
                snapshot.session = session
            }
            return [response(request)]
        case .off:
            snapshot.active = false
            snapshot.session = nil
            return [response(request)]
        case .ack:
            if let eventID = request.eventID { acknowledgedIDs.append(eventID) }
            return [response(request)]
        case .subscribe:
            let events = eventScript.isEmpty ? [Event(type: .state)] : eventScript
            return events.map { response(request, event: $0) }
        }
    }

    public func startSocket(at path: String) throws {
        let socket = UnixSocketServer(path: path) { [weak self] request, _, connection in
            guard let self else { return }
            if request.operation == .subscribe, self.isSessionCycle {
                self.streamSessionCycle(request, on: connection)
            } else {
                let responses = self.handle(request)
                if request.operation == .ack, let eventID = request.eventID {
                    self.notifyAcknowledgement(eventID)
                }
                for response in responses {
                    if !connection.send(response) { break }
                }
            }
        }
        try socket.start()
        lock.lock()
        server = socket
        lock.unlock()
    }

    public func stopSocket() {
        lock.lock()
        let current = server
        server = nil
        lock.unlock()
        current?.stop()
    }

    private func response(
        _ request: Request,
        error: IPCError? = nil,
        event: Event? = nil,
        log: [SessionLogEntry]? = nil
    ) -> Response {
        Response(id: request.id, state: snapshot, error: error, event: event, log: log)
    }

    private func notifyAcknowledgement(_ eventID: String) {
        lock.lock()
        let observer = acknowledgementObserver
        lock.unlock()
        observer?(eventID)
    }

    private var isSessionCycle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return scenario == .sessionCycle
    }

    private func streamSessionCycle(_ request: Request, on connection: ServerConnection) {
        DispatchQueue.global(qos: .utility).async { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.sendSessionCycle(request, on: connection, phase: 0, cycle: 0)
        }
    }

    private func sendSessionCycle(
        _ request: Request, on connection: ServerConnection, phase: Int, cycle: Int
    ) {
        guard !connection.isClosed else { return }
        guard connection.send(cycleResponse(request, phase: phase, cycle: cycle)) else { return }
        let nextPhase = (phase + 1) % 6
        let nextCycle = phase == 5 ? cycle + 1 : cycle
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) {
            [weak self, weak connection] in
            guard let self, let connection else { return }
            self.sendSessionCycle(request, on: connection, phase: nextPhase, cycle: nextCycle)
        }
    }

    private func cycleResponse(_ request: Request, phase: Int, cycle: Int) -> Response {
        let sessionID = "fake-cycle-\(cycle)"
        let active = phase >= 1 && phase <= 4
        let remaining = max(1800 - Double(phase * 300), 0)
        let end = now.addingTimeInterval(remaining)
        let current = StateSnapshot(
            active: active,
            session: active
                ? SessionSnapshot(
                    id: sessionID, startedAt: Self.isoString(now), endsAt: Self.isoString(end),
                    remainingSeconds: remaining, floorPercent: 20, origin: "ssh{athena}",
                    maxEndsAt: Self.isoString(now.addingTimeInterval(8 * 3600))) : nil,
            battery: BatterySnapshot(percent: 61, onAC: false),
            lid: phase >= 3 ? "closed" : "open", thermal: "nominal")
        let event: Event
        switch phase {
        case 0: event = Event(type: .state)
        case 1: event = Event(type: .started, eventID: "started-\(cycle)", needAck: true)
        case 2:
            event = Event(
                type: .warning, eventID: "warning-\(cycle)", needAck: true, warning: "deadline")
        case 3: event = Event(type: .lid)
        case 4:
            event = Event(
                type: .ending, eventID: "ending-\(cycle)", needAck: true,
                reasonCode: "deadline", reason: "Time is up.", sleepExpected: true)
        default:
            event = Event(
                type: .ended, reasonCode: "deadline", reason: "Time is up.", sleep: "requested")
        }
        lock.lock()
        snapshot = current
        lock.unlock()
        return Response(id: request.id, state: current, event: event)
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    private static func defaultLog(for scenario: FakeDaemonScenario) -> [SessionLogEntry] {
        switch scenario {
        case .off, .on, .endingSoon:
            [
                SessionLogEntry(
                    startedAt: "2026-11-24T19:00:00Z",
                    endedAt: "2026-11-24T20:47:00Z",
                    reason: "battery reached 20%",
                    slept: true
                )
            ]
        default:
            []
        }
    }

    private static func snapshot(for scenario: FakeDaemonScenario) -> StateSnapshot {
        switch scenario {
        case .off:
            StateSnapshot(
                active: false,
                battery: BatterySnapshot(percent: 82, onAC: false, charging: false),
                lid: "open",
                thermal: "nominal",
                last: LastSessionSnapshot(
                    startedAt: "2026-11-24T19:00:00Z",
                    endedAt: "2026-11-24T20:47:00Z",
                    reason: "battery reached 20%",
                    slept: true
                )
            )
        case .on:
            activeSnapshot(remaining: 6120)
        case .endingSoon:
            activeSnapshot(remaining: 300)
        case .problem:
            StateSnapshot(daemon: DaemonInfo(reachable: false), lid: "unknown", thermal: "unknown")
        case .problemState:
            StateSnapshot(
                active: false,
                battery: BatterySnapshot(percent: 61, onAC: false, charging: false),
                lid: "closed",
                thermal: "nominal",
                last: LastSessionSnapshot(
                    startedAt: "2026-11-24T19:00:00Z",
                    endedAt: "2026-11-24T20:47:00Z",
                    reason: "battery reached 20%",
                    slept: true
                ),
                problem: ProblemSnapshot(
                    code: "foreign_flag",
                    message: Copy.refusalMessage(.foreignFlag),
                    hint: Copy.refusalHint(.foreignFlag)
                )
            )
        case .refusal:
            StateSnapshot(
                active: false, battery: BatterySnapshot(percent: 18), lid: "open",
                thermal: "nominal")
        case .notInstalled:
            StateSnapshot(daemon: DaemonInfo(reachable: false), lid: "unknown", thermal: "unknown")
        case .sessionCycle:
            StateSnapshot(
                active: false, battery: BatterySnapshot(percent: 61), lid: "open",
                thermal: "nominal")
        }
    }

    private static func defaultEvents(for scenario: FakeDaemonScenario) -> [Event] {
        switch scenario {
        case .off, .on:
            [Event(type: .state)]
        case .endingSoon:
            [Event(type: .state), Event(type: .warning, detail: "ending soon")]
        case .problem:
            [Event(type: .problem, detail: "daemon unavailable")]
        case .problemState:
            [Event(type: .state), Event(type: .problem, detail: "foreign_flag")]
        case .refusal(let code):
            [Event(type: .problem, detail: code.rawValue)]
        case .notInstalled:
            [Event(type: .problem, detail: "not installed")]
        case .sessionCycle:
            [
                Event(type: .state),
                Event(type: .started, eventID: "started-0", needAck: true),
                Event(type: .warning, eventID: "warning-0", needAck: true, warning: "deadline"),
                Event(type: .lid),
                Event(
                    type: .ending, eventID: "ending-0", needAck: true,
                    reasonCode: "deadline", reason: "Time is up.", sleepExpected: true),
                Event(
                    type: .ended, reasonCode: "deadline", reason: "Time is up.", sleep: "requested"),
            ]
        }
    }

    private static func activeSnapshot(remaining: Double) -> StateSnapshot {
        StateSnapshot(
            active: true,
            session: SessionSnapshot(
                id: "fake-session",
                startedAt: "2026-11-27T19:50:00Z",
                endsAt: "2026-11-27T21:32:00Z",
                remainingSeconds: remaining,
                floorPercent: 20,
                origin: "ssh{athena}",
                maxEndsAt: "2026-11-28T02:50:00Z"
            ),
            battery: BatterySnapshot(percent: 61, onAC: false, charging: false, temperatureC: 31.5),
            lid: "closed",
            thermal: "nominal",
            projectedEnd: ProjectionSnapshot(
                reason: "battery_floor", at: "2026-11-27T21:10:00Z"),
            sshSessions: [
                SSHSessionSnapshot(host: "athena", count: 2),
                SSHSessionSnapshot(host: "apollo", count: 1),
            ],
            last: LastSessionSnapshot(
                startedAt: "2026-11-24T19:00:00Z",
                endedAt: "2026-11-24T20:47:00Z",
                reason: "battery reached 20%",
                slept: true
            )
        )
    }

    private static func error(for code: ErrorCode) -> IPCError {
        switch code {
        case .belowFloor:
            IPCError(
                code: code, message: "Battery is at 18%, at or below the 20% floor.",
                hint: "Plug in, or choose a lower floor.")
        case .tooHot:
            IPCError(code: code, message: "The Mac is too hot.", hint: "Let it cool, then retry.")
        case .foreignFlag:
            IPCError(
                code: code, message: "Sleep is disabled outside Roost.",
                hint: "Inspect the sleep setting.")
        case .policyMaximum:
            IPCError(
                code: code, message: "The requested duration exceeds policy.",
                hint: "Choose a shorter duration.")
        case .active:
            IPCError(
                code: code, message: "A session is already active.", hint: "Use `roost extend`.")
        case .inactive:
            IPCError(code: code, message: "No session is active.", hint: "Use `roost status`.")
        case .batteryUnreadable:
            IPCError(
                code: code, message: "Battery level could not be read.",
                hint: "Check the battery, then retry.")
        case .unauthorized:
            IPCError(
                code: code, message: "This user is not authorized.",
                hint: "Run the command as the console user.")
        case .version:
            IPCError(
                code: code, message: "Protocol version is not supported.",
                hint: "Update the client.")
        case .internalError:
            IPCError(
                code: code, message: "The daemon encountered an internal error.",
                hint: "Run `roost doctor`.")
        }
    }
}
