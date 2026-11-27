import Foundation
import RoostIPC

public enum FakeDaemonScenario: Equatable, Sendable {
    case off
    case on
    case endingSoon
    case problem
    case refusal(ErrorCode)
    case notInstalled

    public static func parse(_ name: String) -> FakeDaemonScenario? {
        switch name.lowercased() {
        case "off": return .off
        case "on": return .on
        case "ending-soon", "ending_soon": return .endingSoon
        case "problem": return .problem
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

    public init(
        scenario: FakeDaemonScenario = .off,
        events: [Event] = [],
        log: [SessionLogEntry] = [],
        snapshot: StateSnapshot? = nil
    ) {
        self.scenario = scenario
        eventScript = events.isEmpty ? Self.defaultEvents(for: scenario) : events
        logEntries = log
        self.snapshot = snapshot ?? Self.snapshot(for: scenario)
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
            if let seconds = request.durationSeconds {
                let end = Date().addingTimeInterval(TimeInterval(seconds))
                snapshot.session = SessionSnapshot(
                    id: "fake-session",
                    startedAt: ISO8601DateFormatter().string(from: Date()),
                    endsAt: ISO8601DateFormatter().string(from: end),
                    remainingSeconds: Double(seconds),
                    floorPercent: request.floorPercent ?? 20,
                    origin: request.origin ?? "cli",
                    maxEndsAt: ISO8601DateFormatter().string(from: end)
                )
            }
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
            return [response(request)]
        case .subscribe:
            let events = eventScript.isEmpty ? [Event(type: .state)] : eventScript
            return events.map { response(request, event: $0) }
        }
    }

    public func startSocket(at path: String) throws {
        let socket = UnixSocketServer(path: path) { [weak self] request, _ in
            self?.handle(request) ?? []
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

    private static func snapshot(for scenario: FakeDaemonScenario) -> StateSnapshot {
        switch scenario {
        case .off:
            StateSnapshot(
                active: false, battery: BatterySnapshot(percent: 82), lid: "open",
                thermal: "nominal")
        case .on:
            activeSnapshot(remaining: 3600)
        case .endingSoon:
            activeSnapshot(remaining: 300)
        case .problem:
            StateSnapshot(daemon: DaemonInfo(reachable: false), lid: "unknown", thermal: "unknown")
        case .refusal:
            StateSnapshot(
                active: false, battery: BatterySnapshot(percent: 18), lid: "open",
                thermal: "nominal")
        case .notInstalled:
            StateSnapshot(daemon: DaemonInfo(reachable: false), lid: "unknown", thermal: "unknown")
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
        case .refusal(let code):
            [Event(type: .problem, detail: code.rawValue)]
        case .notInstalled:
            [Event(type: .problem, detail: "not installed")]
        }
    }

    private static func activeSnapshot(remaining: Double) -> StateSnapshot {
        let end = Date().addingTimeInterval(remaining)
        let iso = ISO8601DateFormatter()
        return StateSnapshot(
            active: true,
            session: SessionSnapshot(
                id: "fake-session",
                startedAt: iso.string(from: Date().addingTimeInterval(-600)),
                endsAt: iso.string(from: end),
                remainingSeconds: remaining,
                floorPercent: 20,
                origin: "ssh{athena}",
                maxEndsAt: iso.string(from: end.addingTimeInterval(7 * 3600))
            ),
            battery: BatterySnapshot(percent: 61, onAC: false, charging: false, temperatureC: 31.5),
            lid: "closed",
            thermal: "nominal",
            sshSessions: [SSHSessionSnapshot(host: "athena", count: 2)]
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
