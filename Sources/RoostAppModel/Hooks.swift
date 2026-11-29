import Foundation
import RoostCore
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

public enum HookEvent: String, Codable, Equatable, Sendable {
    case start
    case warn
    case stop
}

/// One user hook to run, with the environment it receives. Roost.app runs it
/// as the user through `/bin/zsh -lc`; roostd never runs user commands.
public struct HookRun: Equatable, Sendable {
    /// Unique per daemon event, so a hook runs once per event.
    public var id: String
    public var event: HookEvent
    public var command: String
    public var environment: [String: String]
    /// For `on_stop`: the stop notification whose ack waits for the hook, so
    /// the hook lands before the Mac sleeps.
    public var holdsAckFor: String?

    public init(
        id: String, event: HookEvent, command: String, environment: [String: String],
        holdsAckFor: String? = nil
    ) {
        self.id = id
        self.event = event
        self.command = command
        self.environment = environment
        self.holdsAckFor = holdsAckFor
    }
}

public enum HookPlanner {
    /// The hook for a daemon event, or nil when none is configured or the end
    /// is urgent (critical heat, shutdown, failsafe recovery).
    public static func plan(
        event: Event, notification: NotificationPlan, snapshot: StateSnapshot?,
        hooks: Config.Hooks
    ) -> HookRun? {
        let hookEvent: HookEvent
        let command: String
        let reason: String
        switch event.type {
        case .started:
            hookEvent = .start
            command = hooks.onStart
            reason = "started"
        case .warning:
            hookEvent = .warn
            command = hooks.onWarn
            reason = event.warning ?? "deadline"
        case .ending:
            guard EndingPolicy.runsHooks(reasonCode: event.reasonCode) else { return nil }
            hookEvent = .stop
            command = hooks.onStop
            reason = event.reasonCode ?? "stopped"
        case .state, .lid, .ended, .problem:
            return nil
        }
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let session = snapshot?.session
        var environment: [String: String] = [
            "ROOST_EVENT": hookEvent.rawValue,
            "ROOST_REASON": reason,
            "ROOST_TITLE": notification.title,
            "ROOST_MESSAGE": notification.body,
            "ROOST_SESSION_ID": notification.sessionID,
            "ROOST_ENDS_AT": session?.endsAt ?? "",
            "ROOST_REMAINING": session.map { String(Int(max($0.remainingSeconds, 0))) } ?? "",
            "ROOST_ORIGIN": session?.origin ?? "",
            "ROOST_BATTERY": snapshot?.battery.percent.map(String.init) ?? "",
        ]
        if event.type == .ending {
            environment["ROOST_SLEEP_EXPECTED"] = (event.sleepExpected ?? false) ? "1" : "0"
        }
        return HookRun(
            id: "\(hookEvent.rawValue)-\(event.eventID ?? notification.identifier)",
            event: hookEvent, command: command, environment: environment,
            holdsAckFor: hookEvent == .stop ? notification.identifier : nil)
    }
}

public struct HookResult: Equatable, Sendable {
    public var exitCode: Int32?
    public var timedOut: Bool
    public var duration: TimeInterval
    public var launchError: String?

    public init(
        exitCode: Int32?, timedOut: Bool, duration: TimeInterval, launchError: String? = nil
    ) {
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.duration = duration
        self.launchError = launchError
    }
}

/// Runs one hook with a hard timeout. The hook's stdin, stdout, and stderr
/// are `/dev/null`; at the timeout it gets SIGTERM, then SIGKILL 0.5 s later.
public enum HookRunner {
    public static func run(
        _ hook: HookRun,
        shell: String = "/bin/zsh",
        timeout: TimeInterval = EndingPolicy.hookTimeout,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> HookResult {
        let started = Date()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lc", hook.command]
        process.environment = baseEnvironment.merging(hook.environment) { _, hookValue in
            hookValue
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return HookResult(
                exitCode: nil, timedOut: false, duration: Date().timeIntervalSince(started),
                launchError: String(describing: error))
        }
        var timedOut = false
        if finished.wait(timeout: .now() + max(timeout, 0)) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 0.5) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
        }
        return HookResult(
            exitCode: timedOut ? nil : process.terminationStatus, timedOut: timedOut,
            duration: Date().timeIntervalSince(started))
    }
}
