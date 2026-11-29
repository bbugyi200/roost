import Foundation

/// Shared timing rules for daemon events, so roostd's ack waits and
/// Roost.app's hook runs agree on which ends are urgent.
public enum EndingPolicy {
    /// How long roostd waits for an app ack on `started` and `warning`.
    public static let notifyAckBudget: TimeInterval = 1

    /// How long roostd waits for an app ack on a normal `ending`. It covers a
    /// 5 s `on_stop` hook plus posting the banner.
    public static let endingAckBudget: TimeInterval = 8

    /// How long roostd waits on an urgent `ending` (critical heat, shutdown,
    /// failsafe recovery). Hooks are skipped for these.
    public static let urgentAckBudget: TimeInterval = 1

    /// Every user hook is stopped after this long.
    public static let hookTimeout: TimeInterval = 5

    /// Reason codes whose end runs on the short budget and skips hooks.
    public static let urgentReasonCodes: Set<String> = [
        "thermal_critical", "shutdown", "failsafe_recovery",
    ]

    public static func isUrgent(reasonCode: String?) -> Bool {
        guard let reasonCode else { return false }
        return urgentReasonCodes.contains(reasonCode)
    }

    public static func ackBudget(reasonCode: String?) -> TimeInterval {
        isUrgent(reasonCode: reasonCode) ? urgentAckBudget : endingAckBudget
    }

    /// Whether Roost.app may run a user hook for an end with this reason.
    public static func runsHooks(reasonCode: String?) -> Bool {
        !isUrgent(reasonCode: reasonCode)
    }
}
