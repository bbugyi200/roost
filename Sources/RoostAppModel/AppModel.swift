import Foundation
import RoostCore
import RoostIPC

public struct AppEnvironment: Equatable, Sendable {
    public var now: Date
    public var localeIdentifier: String
    public var timeZoneIdentifier: String

    public init(
        now: Date = Date(), localeIdentifier: String = Locale.current.identifier,
        timeZoneIdentifier: String = TimeZone.current.identifier
    ) {
        self.now = now
        self.localeIdentifier = localeIdentifier
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    public var locale: Locale { Locale(identifier: localeIdentifier) }
    public var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .current }

    public var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = locale
        value.timeZone = timeZone
        return value
    }
}

public enum AppConnection: Equatable, Sendable {
    case starting
    case connected
    case notInstalled
    case unreachable
}

public enum AppDisconnection: Equatable, Sendable {
    case notInstalled
    case unreachable
}

public enum AppDurationChoice: String, CaseIterable, Equatable, Sendable {
    case thirtyMinutes
    case oneHour
    case twoHours
    case fourHours
    case custom

    public var title: String {
        switch self {
        case .thirtyMinutes: Copy.App.durationThirty
        case .oneHour: Copy.App.durationHour
        case .twoHours: Copy.App.durationTwoHours
        case .fourHours: Copy.App.durationFourHours
        case .custom: Copy.App.custom
        }
    }

    public var seconds: TimeInterval? {
        switch self {
        case .thirtyMinutes: 30 * 60
        case .oneHour: 60 * 60
        case .twoHours: 2 * 60 * 60
        case .fourHours: 4 * 60 * 60
        case .custom: nil
        }
    }

    public static func matching(_ seconds: TimeInterval) -> AppDurationChoice? {
        allCases.first { choice in
            guard let value = choice.seconds else { return false }
            return abs(value - seconds) < 0.5
        }
    }
}

public enum NotificationAuthorization: String, Codable, Equatable, Sendable {
    case unknown
    case notDetermined = "not_determined"
    case denied
    case authorized
    case provisional

    public var allowsDelivery: Bool { self == .authorized || self == .provisional }
}

public enum NotificationCategory: String, Equatable, Sendable {
    case start = "START"
    case warning = "WARN"
    case stop = "STOP"
}

public struct NotificationAction: Equatable, Sendable {
    public var identifier: String
    public var title: String
    public var destructive: Bool

    public init(identifier: String, title: String, destructive: Bool = false) {
        self.identifier = identifier
        self.title = title
        self.destructive = destructive
    }
}

public struct NotificationPlan: Equatable, Sendable {
    public var identifier: String
    public var category: NotificationCategory
    public var title: String
    public var body: String
    public var sessionID: String
    public var eventID: String?
    public var actions: [NotificationAction]

    public var threadIdentifier: String { "roost" }
    public var usesDefaultSound: Bool { true }

    public var userInfo: [String: String] {
        ["session_id": sessionID, "event_id": eventID ?? ""]
    }

    public init(
        identifier: String, category: NotificationCategory, title: String, body: String,
        sessionID: String, eventID: String?, actions: [NotificationAction]
    ) {
        self.identifier = identifier
        self.category = category
        self.title = title
        self.body = body
        self.sessionID = sessionID
        self.eventID = eventID
        self.actions = actions
    }
}

public struct AppState: Equatable, Sendable {
    public var connection: AppConnection
    public var snapshot: StateSnapshot?
    public var config: Config
    public var policy: Policy
    public var now: Date
    public var localeIdentifier: String
    public var timeZoneIdentifier: String
    public var selectedDuration: AppDurationChoice
    public var customDurationText: String
    public var selectedFloor: Int
    public var firstRunDone: Bool
    public var panelOpen: Bool
    public var authorization: NotificationAuthorization
    public var unreachableSince: Date?
    public var reconnectAttempt: Int
    public var requestSequence: UInt64
    public var pendingNotificationAcks: [String: [String]]
    public var pendingNotificationIDs: Set<String>
    public var deliveredNotificationIDs: Set<String>
    public var acknowledgeableNotificationIDs: Set<String>
    public var lastLidSoundAt: Date?
    public var recentSessions: [SessionLogEntry]
    public var configError: String?
    /// Hook runs already started, keyed by `HookRun.id`.
    public var startedHookIDs: Set<String> = []
    /// Stop notifications whose `on_stop` hook is still running.
    public var runningStopHooks: Set<String> = []
    /// Acks held until the stop hook for that notification finishes.
    public var acksAwaitingHooks: [String: [String]] = [:]

    public init(
        connection: AppConnection = .starting, snapshot: StateSnapshot? = nil,
        config: Config = Config(), policy: Policy = Policy(), now: Date = Date(),
        localeIdentifier: String = Locale.current.identifier,
        timeZoneIdentifier: String = TimeZone.current.identifier,
        selectedDuration: AppDurationChoice = .twoHours, customDurationText: String = "",
        selectedFloor: Int = 20, firstRunDone: Bool = true, panelOpen: Bool = false,
        authorization: NotificationAuthorization = .unknown, unreachableSince: Date? = nil,
        reconnectAttempt: Int = 0, requestSequence: UInt64 = 0,
        pendingNotificationAcks: [String: [String]] = [:], pendingNotificationIDs: Set<String> = [],
        deliveredNotificationIDs: Set<String> = [],
        acknowledgeableNotificationIDs: Set<String> = [],
        lastLidSoundAt: Date? = nil, recentSessions: [SessionLogEntry] = [],
        configError: String? = nil
    ) {
        self.connection = connection
        self.snapshot = snapshot
        self.config = config
        self.policy = policy
        self.now = now
        self.localeIdentifier = localeIdentifier
        self.timeZoneIdentifier = timeZoneIdentifier
        self.selectedDuration = selectedDuration
        self.customDurationText = customDurationText
        self.selectedFloor = selectedFloor
        self.firstRunDone = firstRunDone
        self.panelOpen = panelOpen
        self.authorization = authorization
        self.unreachableSince = unreachableSince
        self.reconnectAttempt = reconnectAttempt
        self.requestSequence = requestSequence
        self.pendingNotificationAcks = pendingNotificationAcks
        self.pendingNotificationIDs = pendingNotificationIDs
        self.deliveredNotificationIDs = deliveredNotificationIDs
        self.acknowledgeableNotificationIDs = acknowledgeableNotificationIDs
        self.lastLidSoundAt = lastLidSoundAt
        self.recentSessions = recentSessions
        self.configError = configError
    }

    public var environment: AppEnvironment {
        AppEnvironment(
            now: now, localeIdentifier: localeIdentifier,
            timeZoneIdentifier: timeZoneIdentifier)
    }

    public var isProblem: Bool {
        if snapshot?.problem != nil { return true }
        guard connection == .unreachable, let unreachableSince else { return false }
        return now.timeIntervalSince(unreachableSince) >= 10
    }

    public var blockedStart: Bool {
        guard let snapshot, !snapshot.battery.onAC,
            let percent = snapshot.battery.percent
        else { return false }
        return percent <= selectedFloor
    }

    public var canStart: Bool {
        guard !blockedStart, (policy.minFloor...95).contains(selectedFloor),
            let duration = selectedDurationSeconds
        else { return false }
        return duration.isFinite && duration >= 60 && duration <= policy.maxDuration
    }

    public var selectedDurationSeconds: TimeInterval? {
        if let seconds = selectedDuration.seconds { return seconds }
        return try? DurationParser.parse(
            customDurationText, now: now, calendar: environment.calendar)
    }
}

public enum AppKeyboardIntent: Equatable, Sendable {
    case `return`
    case escape
    case commandPeriod
}

public enum AppUserAction: Equatable, Sendable {
    case selectDuration(AppDurationChoice)
    case selectFloor(Int)
    case customDurationChanged(String)
    case start
    case extend(TimeInterval)
    case stop
    case stopAndSleep
    case dismissFirstRun
    case openPanel
    case closePanel
    case togglePanel
    case keyboard(AppKeyboardIntent)
    case requestAuthorization
    case fetchRecentSessions
}

public enum AppNotificationAction: Equatable, Sendable {
    case extendThirty
    case extendSixty
    case stop
    case open
}

public enum AppInput: Equatable, Sendable {
    case launch(config: Config, policy: Policy, firstRunDone: Bool)
    case connected
    case response(Response)
    case disconnected(AppDisconnection)
    case reconnect
    case tick
    case reloadConfig(config: Config, policy: Policy, error: String?)
    case userAction(AppUserAction)
    case notificationAction(AppNotificationAction)
    case authorizationChanged(NotificationAuthorization)
    case notificationPosted(identifier: String, success: Bool)
    case requestResult(Response)
    case requestRefused(IPCError)
    case logEntries([SessionLogEntry])
    case hookFinished(id: String, holdsAckFor: String?)
}

public enum AppEffect: Equatable, Sendable {
    case send(Request)
    case post(NotificationPlan)
    case ack(eventID: String)
    case playLidSound
    case scheduleReconnect(after: TimeInterval)
    case openPanel
    case closePanel
    case requestAuthorization
    case fetchLog(limit: Int)
    case persistFirstRunDone
    case runHook(HookRun)
}

public enum AppReducer {
    private static let reconnectBackoff: [TimeInterval] = [0.5, 1, 2, 4, 5]

    public static func reduce(
        state input: AppState, input event: AppInput, env: AppEnvironment
    ) -> (AppState, [AppEffect]) {
        var state = input
        state.now = env.now
        state.localeIdentifier = env.localeIdentifier
        state.timeZoneIdentifier = env.timeZoneIdentifier
        var effects: [AppEffect] = []

        switch event {
        case .launch(let config, let policy, let firstRunDone):
            state.config = config
            state.policy = policy.clamped()
            state.firstRunDone = firstRunDone
            state.selectedFloor = config.defaultFloor
            let defaultSeconds =
                (try? DurationParser.parse(
                    config.defaultDuration, now: env.now, calendar: env.calendar)) ?? 2 * 60 * 60
            if let choice = AppDurationChoice.matching(defaultSeconds) {
                state.selectedDuration = choice
                state.customDurationText = ""
            } else {
                state.selectedDuration = .custom
                state.customDurationText = config.defaultDuration
            }
            effects = [
                .fetchLog(limit: 5),
                .send(Request(id: nextRequestID(&state), operation: .subscribe)),
            ]

        case .connected:
            state.connection = .connected
            state.unreachableSince = nil
            state.reconnectAttempt = 0

        case .response(let response):
            state.connection = .connected
            state.unreachableSince = nil
            state.reconnectAttempt = 0
            state.snapshot = response.state
            if response.state.active { markFirstRunDone(state: &state, effects: &effects) }
            if let event = response.event {
                reduceEvent(event, state: &state, effects: &effects)
            }

        case .disconnected(let reason):
            switch reason {
            case .notInstalled:
                state.connection = .notInstalled
                state.unreachableSince = nil
                effects.append(.scheduleReconnect(after: 5))
            case .unreachable:
                state.connection = .unreachable
                state.unreachableSince = state.unreachableSince ?? env.now
                let index = min(state.reconnectAttempt, reconnectBackoff.count - 1)
                effects.append(.scheduleReconnect(after: reconnectBackoff[index]))
                state.reconnectAttempt = min(state.reconnectAttempt + 1, reconnectBackoff.count - 1)
            }

        case .reconnect:
            effects.append(.send(Request(id: nextRequestID(&state), operation: .subscribe)))

        case .tick:
            break

        case .reloadConfig(let config, let policy, let error):
            state.config = config
            state.policy = policy.clamped()
            state.configError = error

        case .userAction(let action):
            reduceUserAction(action, state: &state, effects: &effects, env: env)

        case .notificationAction(let action):
            switch action {
            case .extendThirty:
                effects.append(
                    .send(
                        Request(
                            id: nextRequestID(&state), operation: .extend, origin: "notification",
                            extensionSeconds: 1800)))
            case .extendSixty:
                effects.append(
                    .send(
                        Request(
                            id: nextRequestID(&state), operation: .extend, origin: "notification",
                            extensionSeconds: 3600)))
            case .stop:
                effects.append(
                    .send(
                        Request(
                            id: nextRequestID(&state), operation: .off, origin: "notification",
                            sleep: .auto)))
            case .open:
                state.panelOpen = true
                effects.append(.openPanel)
            }

        case .authorizationChanged(let authorization):
            state.authorization = authorization
            if authorization.allowsDelivery {
                markFirstRunDone(state: &state, effects: &effects)
            }

        case .notificationPosted(let identifier, let success):
            state.pendingNotificationIDs.remove(identifier)
            if success { state.deliveredNotificationIDs.insert(identifier) }
            let eventIDs = state.pendingNotificationAcks.removeValue(forKey: identifier) ?? []
            if success, state.authorization.allowsDelivery {
                if !eventIDs.isEmpty { state.acknowledgeableNotificationIDs.insert(identifier) }
                acknowledge(eventIDs, for: identifier, state: &state, effects: &effects)
            }

        case .hookFinished(let id, let holdsAckFor):
            _ = id
            if let identifier = holdsAckFor {
                state.runningStopHooks.remove(identifier)
                let held = state.acksAwaitingHooks.removeValue(forKey: identifier) ?? []
                effects += held.map { .ack(eventID: $0) }
            }

        case .requestResult(let response):
            state.snapshot = response.state
            if response.state.active { markFirstRunDone(state: &state, effects: &effects) }
            if let error = response.error {
                state.snapshot?.problem = ProblemSnapshot(
                    code: error.code.rawValue, message: error.message, hint: error.hint)
            }

        case .requestRefused(let error):
            if state.snapshot == nil { state.snapshot = StateSnapshot() }
            state.snapshot?.problem = ProblemSnapshot(
                code: error.code.rawValue, message: error.message, hint: error.hint)

        case .logEntries(let entries):
            state.recentSessions = Array(entries.prefix(5))
        }

        return (state, effects)
    }

    private static func reduceEvent(
        _ event: Event, state: inout AppState, effects: inout [AppEffect]
    ) {
        switch event.type {
        case .started, .warning, .ending:
            guard
                let plan = NotificationPlanner.plan(
                    event: event, snapshot: state.snapshot, environment: state.environment)
            else { return }
            if let hook = HookPlanner.plan(
                event: event, notification: plan, snapshot: state.snapshot,
                hooks: state.config.hooks),
                !state.startedHookIDs.contains(hook.id)
            {
                state.startedHookIDs.insert(hook.id)
                if let identifier = hook.holdsAckFor { state.runningStopHooks.insert(identifier) }
                effects.append(.runHook(hook))
            }
            if state.deliveredNotificationIDs.contains(plan.identifier) {
                if event.needAck, let eventID = event.eventID, state.authorization.allowsDelivery {
                    if state.acknowledgeableNotificationIDs.contains(plan.identifier) {
                        acknowledge(
                            [eventID], for: plan.identifier, state: &state, effects: &effects)
                    }
                }
                return
            }
            if state.pendingNotificationIDs.contains(plan.identifier) {
                if event.needAck, let eventID = event.eventID {
                    var eventIDs = state.pendingNotificationAcks[plan.identifier] ?? []
                    if !eventIDs.contains(eventID) { eventIDs.append(eventID) }
                    state.pendingNotificationAcks[plan.identifier] = eventIDs
                }
                return
            }
            state.pendingNotificationIDs.insert(plan.identifier)
            if event.needAck, let eventID = event.eventID {
                state.pendingNotificationAcks[plan.identifier] = [eventID]
            }
            effects.append(.post(plan))

        case .lid:
            guard state.config.lidCloseSound, state.snapshot?.active == true else { return }
            if let last = state.lastLidSoundAt, state.now.timeIntervalSince(last) < 10 { return }
            state.lastLidSoundAt = state.now
            effects.append(.playLidSound)

        case .problem:
            if state.snapshot == nil { state.snapshot = StateSnapshot() }
            if state.snapshot?.problem == nil {
                state.snapshot?.problem = ProblemSnapshot(
                    code: event.detail ?? "daemon", message: Copy.App.problemTitle,
                    hint: Copy.App.installCommand)
            }

        case .state, .ended:
            break
        }
    }

    private static func reduceUserAction(
        _ action: AppUserAction, state: inout AppState, effects: inout [AppEffect],
        env: AppEnvironment
    ) {
        switch action {
        case .selectDuration(let choice):
            state.selectedDuration = choice
            if choice != .custom { state.customDurationText = "" }
        case .selectFloor(let floor):
            guard floor >= state.policy.minFloor, floor <= 95 else { return }
            state.selectedFloor = floor
        case .customDurationChanged(let text):
            state.selectedDuration = .custom
            state.customDurationText = text
        case .start:
            guard state.canStart, let duration = state.selectedDurationSeconds else { return }
            effects.append(
                .send(
                    Request(
                        id: nextRequestID(&state), operation: .on,
                        durationSeconds: Int(duration.rounded(.up)),
                        floorPercent: state.selectedFloor, origin: "menu")))
        case .extend(let seconds):
            guard seconds.isFinite, seconds > 0 else { return }
            effects.append(
                .send(
                    Request(
                        id: nextRequestID(&state), operation: .extend, origin: "menu",
                        extensionSeconds: Int(seconds.rounded(.up)))))
        case .stop:
            effects.append(
                .send(
                    Request(
                        id: nextRequestID(&state), operation: .off, origin: "menu", sleep: .auto)))
        case .stopAndSleep:
            effects.append(
                .send(
                    Request(
                        id: nextRequestID(&state), operation: .off, origin: "menu", sleep: .now)))
        case .dismissFirstRun:
            state.firstRunDone = true
            effects.append(.persistFirstRunDone)
        case .openPanel:
            guard !state.panelOpen else { return }
            state.panelOpen = true
            effects.append(.openPanel)
        case .togglePanel:
            state.panelOpen.toggle()
            effects.append(state.panelOpen ? .openPanel : .closePanel)
        case .closePanel:
            state.panelOpen = false
            effects.append(.closePanel)
        case .keyboard(.return):
            reduceUserAction(.start, state: &state, effects: &effects, env: env)
        case .keyboard(.escape):
            reduceUserAction(.closePanel, state: &state, effects: &effects, env: env)
        case .keyboard(.commandPeriod):
            reduceUserAction(.stop, state: &state, effects: &effects, env: env)
        case .requestAuthorization:
            effects.append(.requestAuthorization)
        case .fetchRecentSessions:
            effects.append(.fetchLog(limit: 5))
        }
    }

    /// Sends acks now, or holds them while the stop hook for that notification
    /// still runs, so `on_stop` lands before roostd clears the flag and sleeps.
    private static func acknowledge(
        _ eventIDs: [String], for identifier: String, state: inout AppState,
        effects: inout [AppEffect]
    ) {
        guard !eventIDs.isEmpty else { return }
        if state.runningStopHooks.contains(identifier) {
            var held = state.acksAwaitingHooks[identifier] ?? []
            for eventID in eventIDs where !held.contains(eventID) { held.append(eventID) }
            state.acksAwaitingHooks[identifier] = held
            return
        }
        effects += eventIDs.map { .ack(eventID: $0) }
    }

    private static func nextRequestID(_ state: inout AppState) -> String {
        defer { state.requestSequence &+= 1 }
        return "app-\(state.requestSequence)"
    }

    private static func markFirstRunDone(state: inout AppState, effects: inout [AppEffect]) {
        guard !state.firstRunDone else { return }
        state.firstRunDone = true
        effects.append(.persistFirstRunDone)
    }
}

public enum NotificationPlanner {
    public static func plan(
        event: Event, snapshot: StateSnapshot?, environment: AppEnvironment
    ) -> NotificationPlan? {
        guard let session = snapshot?.session else { return nil }
        let sessionID = session.id
        let eventID = event.eventID
        let startActions = actions(for: .start)
        let warningActions = actions(for: .warning)
        switch event.type {
        case .started:
            let endsAt =
                Self.date(session.endsAt)
                ?? environment.now.addingTimeInterval(session.remainingSeconds)
            let origin = SessionOrigin(wireValue: session.origin) ?? .cli
            let copy = Copy.startNotification(
                endsAt: endsAt, floor: session.floorPercent, origin: origin)
            return NotificationPlan(
                identifier: "START-\(sessionID)", category: .start, title: copy.title,
                body: copy.body, sessionID: sessionID, eventID: eventID, actions: startActions)
        case .warning:
            let endsAt =
                Self.date(session.endsAt)
                ?? environment.now.addingTimeInterval(session.remainingSeconds)
            let warning: Engine.WarningKind
            let suffix: String
            if event.warning == "battery_floor" {
                let current = event.batteryPercent ?? snapshot?.battery.percent ?? 0
                warning = .batteryFloor(current: current, threshold: session.floorPercent)
                suffix = "battery_floor"
            } else {
                warning = .deadline
                suffix = event.warning ?? "deadline"
            }
            let copy = Copy.warningNotification(
                warning, endsAt: endsAt, secondsRemaining: session.remainingSeconds)
            return NotificationPlan(
                identifier: "WARN-\(sessionID)-\(suffix)", category: .warning,
                title: copy.title, body: copy.body, sessionID: sessionID, eventID: eventID,
                actions: warningActions)
        case .ending:
            let copy = Copy.stopNotification(
                reasonText: event.reason ?? Copy.App.offHeading,
                sleepExpected: event.sleepExpected ?? false)
            return NotificationPlan(
                identifier: "STOP-\(sessionID)", category: .stop, title: copy.title,
                body: copy.body, sessionID: sessionID, eventID: eventID, actions: [])
        case .state, .lid, .ended, .problem:
            return nil
        }
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let value = formatter.date(from: text) { return value }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
