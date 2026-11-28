import Foundation

public enum Copy {
    public static func offStatus() -> String {
        "Roost is off · closing the lid sleeps the Mac"
    }

    public static func onStatus(remaining: TimeInterval, endsAt: Date, floor: Int) -> String {
        "Roost is on · until \(Format.clock(endsAt)) (\(Format.durationWords(remaining))) or \(floor)% battery, whichever comes first"
    }

    public static func refusal(_ refusal: Refusal) -> [String] {
        ["✗ \(refusal.message)", "→ \(refusal.hint)"]
    }

    public static func refusalMessage(_ refusal: Refusal) -> String {
        switch refusal {
        case .belowFloor(let current, let floor):
            "Battery is at \(current)%, at or below the \(floor)% floor."
        case .batteryUnreadable:
            "Battery level could not be read."
        case .tooHot(let thermal, let temperature, let maximum):
            if let temperature {
                "The Mac is too hot (battery \(Format.temperature(temperature))°C; limit \(Format.temperature(maximum))°C)."
            } else {
                "The Mac is too hot (thermal state \(thermal.rawValue))."
            }
        case .foreignFlag:
            "Sleep is disabled outside Roost."
        case .flagStateUnknown:
            "The sleep-disabled state could not be verified."
        case .alreadyActive:
            "A Roost session is already active."
        case .policyMaximum(let requested, let maximum):
            "The requested duration (\(Format.durationWords(TimeInterval(requested)))) exceeds the \(Format.durationWords(TimeInterval(maximum))) policy limit."
        case .durationTooShort:
            "A Roost session must last at least one minute."
        case .floorOutOfRange(let requested, let minimum, let maximum):
            "The battery floor \(requested)% must be between \(minimum)% and \(maximum)%."
        }
    }

    public static func refusalHint(_ refusal: Refusal) -> String {
        switch refusal {
        case .belowFloor: "Plug in, or choose a lower floor with `roost on --floor N`."
        case .batteryUnreadable: "Check the battery, then retry `roost on`."
        case .tooHot: "Let the Mac cool, then retry `roost on`."
        case .foreignFlag: "Inspect the sleep setting before starting a session."
        case .flagStateUnknown: "Verify the sleep setting, then retry `roost on`."
        case .alreadyActive: "Use `roost extend` or `roost off`."
        case .policyMaximum, .durationTooShort: "Choose a duration within the configured policy."
        case .floorOutOfRange: "Choose a floor within the allowed range."
        }
    }

    public static func stopReason(_ reason: StopReason) -> String {
        switch reason {
        case .deadline: "Time is up."
        case .batteryFloor(let floor): "Battery reached the \(floor)% floor."
        case .batteryUnreadable: "Battery level could not be read."
        case .thermalCritical, .thermalSerious: "The Mac got too hot."
        case .batteryTooHot(let value): "The battery got too hot (\(Format.temperature(value))°C)."
        case .stopped(let origin): "Stopped from \(origin.displayName)."
        case .rebooted: "The Mac restarted."
        case .shutdown: "The Mac is shutting down."
        case .logout: "The owner logged out or switched users."
        case .externalFlagChange: "The sleep setting was changed outside Roost."
        case .flagStateUnknown: "The sleep-disabled state could not be verified."
        case .failsafeRecovery: "Recovered by the failsafe."
        case .uninstall: "Roost is being uninstalled."
        }
    }

    public static func stop(reason: StopReason, sleepRequested: Bool) -> String {
        sleepRequested
            ? "\(reason.description) Sleep requested."
            : "\(reason.description) Normal sleep is back."
    }

    public static func unauthorized() -> (message: String, hint: String) {
        (
            "This user is not authorized.",
            "Run the command as the console user."
        )
    }

    public static func inactiveSession() -> (message: String, hint: String) {
        (
            "No session is active.",
            "Use `roost status`."
        )
    }

    public static func clearFailedProblem() -> (message: String, hint: String) {
        (
            "The sleep setting could not be cleared.",
            "Run `roost off`, then inspect the sleep setting."
        )
    }

    public static func policyMissingProblem() -> (message: String, hint: String) {
        (
            "No policy file was found; built-in defaults apply.",
            "Ask an administrator to review the policy."
        )
    }

    public static func startNotification(endsAt: Date, floor: Int, origin: SessionOrigin) -> (
        title: String, body: String
    ) {
        (
            "Roost is on",
            "Awake with the lid closed until \(Format.clock(endsAt)) or \(floor)% battery. Started from \(origin.displayName)."
        )
    }

    public static func stopNotification(
        reason: StopReason, sleepRequested: Bool, sleepConfirmed: Bool
    ) -> (title: String, body: String) {
        stopNotification(
            reasonText: reason.description,
            sleepRequested: sleepRequested,
            sleepConfirmed: sleepConfirmed
        )
    }

    public static func stopNotification(
        reasonText: String, sleepRequested: Bool, sleepConfirmed: Bool
    ) -> (title: String, body: String) {
        let ending =
            sleepConfirmed
            ? "The Mac slept." : (sleepRequested ? "Sleep was requested." : "Normal sleep is back.")
        return ("Roost is off", "\(reasonText) \(ending)")
    }

    public static func alreadyConverged() -> String {
        "Already converged"
    }

    public static func installActiveSession() -> (message: String, hint: String) {
        ("A Roost session is active.", "roost off")
    }

    public static func installOwnerMissing() -> (message: String, hint: String) {
        (
            "No install owner was resolved.",
            "Pass --owner USER or run through sudo so SUDO_UID is set."
        )
    }

    public static func installOwnerNotFound(_ spec: String) -> (message: String, hint: String) {
        ("Owner \(spec) was not found.", "Pass a user name or numeric uid with --owner.")
    }

    public static func installMissingBinaries(_ directory: String) -> (
        message: String, hint: String
    ) {
        (
            "`--from \(directory)` must contain both roost and roostd.",
            "Build both binaries into the same directory."
        )
    }

    public static func installHashMismatch(actual: String, expected: String) -> (
        message: String, hint: String
    ) {
        (
            "The plan hash is \(actual); expected \(expected).",
            "roost install --dry-run"
        )
    }

    public static func installNeedsYes() -> (message: String, hint: String) {
        ("Refusing to apply without confirmation.", "Re-run with --yes or --dry-run.")
    }

    public static func installApplyPrompt() -> String {
        "Apply this plan? [y/N]"
    }

    public static func uninstallClearFailed() -> (message: String, hint: String) {
        (
            "The sleep setting could not be cleared.",
            "sudo pmset -a disablesleep 0"
        )
    }

    public static func uninstallForeignFlag() -> String {
        "Sleep is disabled outside Roost; the flag was left unchanged."
    }

    public static func installVerifyFailed(_ detail: String) -> (message: String, hint: String) {
        ("Install verification failed: \(detail).", "roost install --dry-run")
    }

    public static func warningNotification(_ warning: Engine.WarningKind, endsAt: Date) -> (
        title: String, body: String
    ) {
        switch warning {
        case .deadline:
            (
                "Roost ends soon",
                "The session ends at \(Format.clock(endsAt)). The Mac sleeps if its lid is closed."
            )
        case .batteryFloor(let current, let threshold):
            ("Battery is getting low", "Battery is at \(current)% · Roost stops at \(threshold)%.")
        }
    }
}
