import Foundation
import RoostCore

/// Action identifiers shared by the registered categories, the planner, and the app's
/// notification delegate.
public enum NotificationActionID {
    public static let extendThirty = "EXTEND_30"
    public static let extendSixty = "EXTEND_60"
    public static let stop = "STOP"
}

/// One category the app registers with the notification center at launch.
public struct NotificationCategoryPlan: Equatable, Sendable {
    public var category: NotificationCategory
    public var actions: [NotificationAction]

    public var identifier: String { category.rawValue }

    public init(category: NotificationCategory, actions: [NotificationAction]) {
        self.category = category
        self.actions = actions
    }
}

extension NotificationPlanner {
    /// The START, WARN, and STOP categories, in registration order.
    public static let categories: [NotificationCategoryPlan] = [
        NotificationCategoryPlan(category: .start, actions: actions(for: .start)),
        NotificationCategoryPlan(category: .warning, actions: actions(for: .warning)),
        NotificationCategoryPlan(category: .stop, actions: actions(for: .stop)),
    ]

    /// The actions a category offers. Plans and registration both read this table.
    public static func actions(for category: NotificationCategory) -> [NotificationAction] {
        switch category {
        case .start:
            [
                NotificationAction(
                    identifier: NotificationActionID.extendThirty, title: Copy.App.extendThirty),
                NotificationAction(
                    identifier: NotificationActionID.stop, title: Copy.App.stop, destructive: true),
            ]
        case .warning:
            [
                NotificationAction(
                    identifier: NotificationActionID.extendThirty, title: Copy.App.extendThirty),
                NotificationAction(
                    identifier: NotificationActionID.extendSixty, title: Copy.App.extendSixty),
                NotificationAction(identifier: NotificationActionID.stop, title: Copy.App.stop),
            ]
        case .stop:
            []
        }
    }
}

extension AppNotificationAction {
    /// Maps a notification response to a reducer action. The platform's default action (a
    /// click on the banner) opens the panel. Dismissals and unknown identifiers map to nil.
    public init?(actionIdentifier: String, defaultActionIdentifier: String) {
        switch actionIdentifier {
        case NotificationActionID.extendThirty: self = .extendThirty
        case NotificationActionID.extendSixty: self = .extendSixty
        case NotificationActionID.stop: self = .stop
        case defaultActionIdentifier: self = .open
        default: return nil
        }
    }
}

public enum NotificationAlertStyle: String, Codable, Equatable, Sendable {
    case none
    case banner
    case alert
}

/// What `Roost --notification-status` prints: the app's notification settings as the
/// system reports them.
public struct NotificationStatusReport: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var bundleID: String
    public var authorization: NotificationAuthorization
    public var alertStyle: NotificationAlertStyle
    public var soundEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case bundleID = "bundle_id"
        case authorization
        case alertStyle = "alert_style"
        case soundEnabled = "sound_enabled"
    }

    public init(
        bundleID: String, authorization: NotificationAuthorization,
        alertStyle: NotificationAlertStyle, soundEnabled: Bool,
        schemaVersion: Int = NotificationStatusReport.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.bundleID = bundleID
        self.authorization = authorization
        self.alertStyle = alertStyle
        self.soundEnabled = soundEnabled
    }

    /// Pretty, key-sorted JSON with a trailing newline.
    public func jsonText() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self) + "\n"
    }

    /// The human-readable form, one aligned label per line.
    public func humanText() -> String {
        let rows = [
            (Copy.App.notificationStatusBundle, bundleID),
            (
                Copy.App.notificationStatusAuthorization,
                authorization.rawValue.replacingOccurrences(of: "_", with: " ")
            ),
            (Copy.App.notificationStatusAlertStyle, alertStyle.rawValue),
            (
                Copy.App.notificationStatusSound,
                soundEnabled ? Copy.App.notificationStatusOn : Copy.App.notificationStatusOff
            ),
        ]
        let width = rows.map(\.0.count).max() ?? 0
        let lines = rows.map { label, value in
            "  " + label.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + value
        }
        return ([Copy.App.notificationStatusTitle] + lines).joined(separator: "\n") + "\n"
    }
}
