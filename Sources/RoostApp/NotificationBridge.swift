import AppKit
import Foundation
import RoostAppModel
import RoostCore
import UserNotifications
import os

private let notificationLogger = Logger(subsystem: "com.bbugyi.roost", category: "app")

/// `UNUserNotificationCenter` traps outside an app bundle, so every use is gated on
/// running from `Roost.app` with the production bundle identifier.
enum NotificationContext {
    static let bundleIdentifier = "com.bbugyi.roost"

    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier == bundleIdentifier
            && Bundle.main.bundleURL.pathExtension == "app"
    }
}

/// Pure translations from notification-center settings to model values. Nonisolated, so
/// the center's background completion handlers can call them.
enum NotificationSettingsMapping {
    static func authorization(_ status: UNAuthorizationStatus) -> NotificationAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized: .authorized
        case .provisional: .provisional
        @unknown default: .unknown
        }
    }

    static func alertStyle(_ style: UNAlertStyle) -> NotificationAlertStyle {
        switch style {
        case .none: .none
        case .banner: .banner
        case .alert: .alert
        @unknown default: .none
        }
    }

    static func report(_ settings: UNNotificationSettings) -> NotificationStatusReport {
        NotificationStatusReport(
            bundleID: NotificationContext.bundleIdentifier,
            authorization: authorization(settings.authorizationStatus),
            alertStyle: alertStyle(settings.alertStyle),
            soundEnabled: settings.soundSetting == .enabled)
    }

    static func category(_ plan: NotificationCategoryPlan) -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: plan.identifier,
            actions: plan.actions.map { action in
                UNNotificationAction(
                    identifier: action.identifier, title: action.title,
                    options: action.destructive ? [.destructive] : [])
            },
            intentIdentifiers: [], options: [])
    }

    static func request(_ plan: NotificationPlan) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.categoryIdentifier = plan.category.rawValue
        content.threadIdentifier = plan.threadIdentifier
        content.sound = plan.usesDefaultSound ? .default : nil
        content.userInfo = plan.userInfo
        return UNNotificationRequest(identifier: plan.identifier, content: content, trigger: nil)
    }
}

/// What one post produced: whether the center accepted the request, the authorization
/// read right after it, and the error text when the add failed.
struct NotificationPostResult: Sendable {
    var added: Bool
    var authorization: NotificationAuthorization
    var error: String?
}

typealias PostCompletion = @MainActor @Sendable (NotificationPostResult) -> Void
typealias AuthorizationCompletion = @MainActor @Sendable (NotificationAuthorization) -> Void
typealias PresentationHandler = (UNNotificationPresentationOptions) -> Void

/// The app's only bridge to `UNUserNotificationCenter`. It is created only in the bundle
/// context. Completion handlers arrive on the center's queue and hop to the main actor.
@MainActor
final class NotificationBridge: NSObject, UNUserNotificationCenterDelegate {
    /// Receives banner actions and clicks, already mapped to reducer actions.
    var onAction: ((AppNotificationAction) -> Void)?

    private override init() { super.init() }

    static func makeIfAvailable() -> NotificationBridge? {
        guard NotificationContext.isAvailable else {
            notificationLogger.notice(
                "notifications disabled: not running from the com.bbugyi.roost app bundle")
            return nil
        }
        return NotificationBridge()
    }

    /// Sets the delegate and registers the categories. Call before launch finishes, so a
    /// click that launched the app is still delivered.
    func install() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(
            Set(NotificationPlanner.categories.map(NotificationSettingsMapping.category)))
        notificationLogger.info(
            "notification categories registered: \(NotificationPlanner.categories.map(\.identifier).joined(separator: ","), privacy: .public)"
        )
    }

    func readAuthorization(_ completion: @escaping AuthorizationCompletion) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let authorization = NotificationSettingsMapping.authorization(
                settings.authorizationStatus)
            Task { @MainActor in completion(authorization) }
        }
    }

    /// Adds the request at once, then reads fresh authorization so the reducer's ack rule
    /// never acts on a stale status. Never blocks the main actor.
    func post(_ plan: NotificationPlan, completion: @escaping PostCompletion) {
        let request = NotificationSettingsMapping.request(plan)
        UNUserNotificationCenter.current().add(request) { error in
            let message = error.map { String(describing: $0) }
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let result = NotificationPostResult(
                    added: error == nil,
                    authorization: NotificationSettingsMapping.authorization(
                        settings.authorizationStatus),
                    error: message)
                Task { @MainActor in completion(result) }
            }
        }
    }

    /// Shows the system prompt. Only the first-run card's button may call this.
    func requestAuthorization(_ completion: @escaping AuthorizationCompletion) {
        let options: UNAuthorizationOptions = [.alert, .sound]
        UNUserNotificationCenter.current().requestAuthorization(options: options) {
            granted, error in
            let message = error.map { String(describing: $0) } ?? "none"
            notificationLogger.notice(
                "notification authorization request: granted=\(granted, privacy: .public) error=\(message, privacy: .public)"
            )
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let authorization = NotificationSettingsMapping.authorization(
                    settings.authorizationStatus)
                Task { @MainActor in completion(authorization) }
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping PresentationHandler
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionIdentifier = response.actionIdentifier
        let requestIdentifier = response.notification.request.identifier
        completionHandler()
        Task { @MainActor in
            self.receive(actionIdentifier: actionIdentifier, requestIdentifier: requestIdentifier)
        }
    }

    private func receive(actionIdentifier: String, requestIdentifier: String) {
        guard
            let action = AppNotificationAction(
                actionIdentifier: actionIdentifier,
                defaultActionIdentifier: UNNotificationDefaultActionIdentifier)
        else {
            notificationLogger.info(
                "notification response ignored: \(actionIdentifier, privacy: .public) on \(requestIdentifier, privacy: .public)"
            )
            return
        }
        notificationLogger.info(
            "notification response \(actionIdentifier, privacy: .public) on \(requestIdentifier, privacy: .public)"
        )
        onAction?(action)
    }

    /// `Roost --notification-status`: reads the settings without starting the app. Safe
    /// while the app runs, because it neither sets the delegate nor shows a status item.
    nonisolated static func statusReport(timeout: TimeInterval) -> NotificationStatusReport? {
        let box = ReportBox()
        let done = DispatchSemaphore(value: 0)
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            box.set(NotificationSettingsMapping.report(settings))
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return box.get()
    }
}

private final class ReportBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: NotificationStatusReport?

    func set(_ report: NotificationStatusReport) {
        lock.lock()
        value = report
        lock.unlock()
    }

    func get() -> NotificationStatusReport? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Plays the lid-close cue: one soft, short system sound at the system volume. The first
/// play in a process can take seconds while CoreAudio warms up, so each play logs its
/// duration.
@MainActor
final class LidSoundPlayer {
    static let soundName = "Tink"
    private var sound: NSSound?

    /// Loads the sound ahead of the first lid close.
    func preload() {
        if sound == nil { sound = NSSound(named: NSSound.Name(Self.soundName)) }
    }

    func play() {
        preload()
        guard let sound else {
            notificationLogger.error(
                "lid sound \(Self.soundName, privacy: .public) is unavailable")
            return
        }
        let started = Date()
        if sound.isPlaying { sound.stop() }
        sound.play()
        let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        notificationLogger.info("lid sound played in \(milliseconds, privacy: .public) ms")
    }
}
