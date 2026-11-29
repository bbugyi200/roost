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

    public static func stopNotification(reasonText: String, sleepExpected: Bool) -> (
        title: String, body: String
    ) {
        let ending = sleepExpected ? "Normal sleep is back. Sleeping now." : "Normal sleep is back."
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

    public static func installMissingAppBundle(_ directory: String) -> (
        message: String, hint: String
    ) {
        (
            "`--from \(directory)` has no Roost.app.",
            "Run just bundle (or scripts/bundle.sh)."
        )
    }

    public static func installAppSkippedRoot() -> String {
        "app skipped · owner is root"
    }

    public static func installAgentNextLogin() -> String {
        "agent loads at next login"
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

    public static func warningNotification(
        _ warning: Engine.WarningKind, endsAt: Date, secondsRemaining: TimeInterval? = nil
    ) -> (
        title: String, body: String
    ) {
        switch warning {
        case .deadline:
            (
                "Roost ends in \(Format.spokenDuration(secondsRemaining ?? 10 * 60))",
                "At \(Format.clock(endsAt)) the Mac goes back to normal sleep, and sleeps right away if the lid is closed."
            )
        case .batteryFloor(let current, let threshold):
            ("Roost ends soon", "Battery is at \(current)% · Roost stops at \(threshold)%.")
        }
    }

    public enum App {
        public static let title = "Roost"
        public static let more = "More"
        public static let lastLabel = "Last"
        public static let customPlaceholder = "45m, 2h30m, until 18:00"
        public static let durationThirty = "30m"
        public static let durationHour = "1h"
        public static let durationTwoHours = "2h"
        public static let durationFourHours = "4h"
        public static let slept = "slept"
        public static let didNotSleep = "did not sleep"
        public static let offHeading = "Closing the lid sleeps the Mac."
        public static let activeHeading = "Awake with lid closed"
        public static let durationSection = "STAY AWAKE FOR"
        public static let floorSection = "STOP AT BATTERY"
        public static let start = "Stay awake with lid closed"
        public static let custom = "Custom…"
        public static let blockedStart = "Battery is at %d%% — plug in or pick a lower floor"
        public static let notInstalledTitle = "Roost is not installed"
        public static let installCommand = "sudo roost install"
        public static let problemTitle = "Roost can’t reach the daemon"
        public static let firstRunTitle =
            "Roost keeps this Mac awake with the lid closed, for a while."
        public static let firstRunBody =
            "Pick how long, close the lid, and it goes to sleep on its own when time is up or the battery gets low. Keep it on a desk, not in a bag."
        public static let allowNotifications = "Allow notifications"
        public static let dismissFirstRun = "Not now"
        public static let noRecentSessions = "No recent sessions"
        public static func configError(_ details: String) -> String {
            "Config could not be read (\(details)); built-in defaults are in use."
        }
        public static let extendThirty = "+30 min"
        public static let extendSixty = "+1 hour"
        public static let stop = "Stop"
        public static let stopAndSleep = "Stop & Sleep"
        public static let stopMenu = "Stop ▾"
        public static let recentSessions = "Recent sessions"
        public static let openConfig = "Open config"
        public static let about = "About"
        public static let quit = "Quit"
        public static let returnKey = "Return"
        public static let escapeKey = "Escape"
        public static let commandPeriod = "Command-period"
        public static let batteryLabel = "Battery"
        public static let powerLabel = "Power"
        public static let heatLabel = "Heat"
        public static let sshLabel = "SSH"
        public static let leftUntil = "left · until"
        public static let customDurationTooShort = "A Roost session must last at least one minute."
        public static let customDurationTooLong = "Duration exceeds the configured policy limit."
        public static let customDurationInvalid = "Enter a duration such as 45m or until 18:00."
        public static let startFooter = "Start, then close the lid."
        public static let whicheverComesFirst = "whichever comes first."
        public static let normalHeat = "Normal"
        public static let warmHeat = "Warm"
        public static let hotHeat = "Too hot"
        public static let unknown = "Unknown"
        public static let unknownBattery = "unknown"
        public static let onAC = "On AC"
        public static let onACCharging = "On AC, charging"
        public static let onBattery = "On battery"
        public static let lid = "Lid"
        public static let projectionApproximation = "≈"
        public static let atThisRate = "at this rate"
        public static let stopsAt = "stops at"
        public static let batteryWord = "battery"
        public static let endsWord = "Ends"
        public static let atWord = "at"
        public static let emptyValue = "—"
        public static let selectedMarker = "●"
        public static let disabledSuffix = " (disabled)"
        public static let panelFooterDivider = " / "
        public static let menuDivider = " | "
        public static let detailDivider = " · "
        public static let startedAtLabel = "started"
        public static let powerSeparator = " · "
        public static let tooltipOff = "Roost: off — closing the lid sleeps the Mac"
        public static let notificationStatusTitle = "Roost notifications"
        public static let notificationStatusBundle = "bundle"
        public static let notificationStatusAuthorization = "authorization"
        public static let notificationStatusAlertStyle = "alert style"
        public static let notificationStatusSound = "sound"
        public static let notificationStatusOn = "on"
        public static let notificationStatusOff = "off"
        public static let notificationStatusUsage = "usage: Roost --notification-status [--json]"
        public static let notificationStatusNeedsBundle =
            "Roost: --notification-status needs the Roost.app bundle (com.bbugyi.roost); run Roost.app/Contents/MacOS/Roost."
        public static let notificationStatusTimedOut =
            "Roost: the notification center did not answer within 5 seconds."

        public static func tooltipOn(endsAt: String, floor: Int) -> String {
            "Roost: awake with the lid closed until \(endsAt) or \(floor)% battery"
        }

        public static func voiceOverOff() -> String { tooltipOff }

        public static func voiceOverOn(endsAt: String, floor: Int) -> String {
            tooltipOn(endsAt: endsAt, floor: floor)
        }

        public static func projection(at: String) -> String {
            "\(projectionApproximation) \(at) \(atThisRate)"
        }

        public static func powerLine(isOnAC: Bool, isCharging: Bool, lidState: String) -> String {
            let source = isOnAC ? (isCharging ? onACCharging : onAC) : onBattery
            return "\(source)\(powerSeparator)\(lid) \(lidState)"
        }

        public static func batteryLine(percent: Int?, floor: Int?) -> String {
            let value = percent.map { "\($0)%" } ?? unknownBattery
            guard let floor else { return value }
            return "\(value)\(powerSeparator)\(stopsAt) \(floor)%"
        }

        public static func endsAt(end: String, floor: Int) -> String {
            "\(endsWord) \(end) or \(atWord) \(floor)% \(batteryWord), \(whicheverComesFirst)"
        }

        public static func customPreview(end: String) -> String { "\(endsWord) \(end)" }

        public static func heat(_ raw: String) -> String {
            switch raw {
            case "nominal": normalHeat
            case "fair": warmHeat
            case "serious", "critical": hotHeat
            default: unknown
            }
        }

        public static func lastSession(range: String, reason: String, slept: String?) -> String {
            "\(range)\(detailDivider)\(reason)\(slept.map { "\(detailDivider)\($0)" } ?? "")"
        }

        public static func lastSession(reason: String, slept: String?) -> String {
            "\(reason)\(slept.map { "\(detailDivider)\($0)" } ?? "")"
        }
    }
}
