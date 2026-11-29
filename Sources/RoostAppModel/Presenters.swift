import Foundation
import RoostCore
import RoostIPC

public enum StatusItemTint: String, Equatable, Sendable {
    case none
    case orange
}

public enum StatusItemBadge: String, Equatable, Sendable {
    case none
    case exclamationmark
}

public struct StatusItemPresentation: Equatable, Sendable {
    public var glyph: String
    public var countdown: String?
    public var tint: StatusItemTint
    public var badge: StatusItemBadge
    public var tooltip: String
    public var voiceOverLabel: String

    public init(
        glyph: String, countdown: String?, tint: StatusItemTint, badge: StatusItemBadge,
        tooltip: String, voiceOverLabel: String
    ) {
        self.glyph = glyph
        self.countdown = countdown
        self.tint = tint
        self.badge = badge
        self.tooltip = tooltip
        self.voiceOverLabel = voiceOverLabel
    }
}

public struct ChipPresentation: Equatable, Sendable {
    public var title: String
    public var selected: Bool
    public var disabled: Bool

    public init(title: String, selected: Bool, disabled: Bool) {
        self.title = title
        self.selected = selected
        self.disabled = disabled
    }
}

public enum PanelStateKind: String, CaseIterable, Equatable, Sendable {
    case off
    case customEntry = "custom-entry"
    case belowFloor = "below-floor"
    case notInstalled = "not-installed"
    case on
    case endingSoon = "ending-soon"
    case problem
    case firstRun = "first-run"
}

public struct PanelPresentation: Equatable, Sendable {
    public var kind: PanelStateKind
    public var title: String
    public var subtitle: String?
    public var countdown: String?
    public var leftUntil: String?
    public var progress: Double?
    public var batteryLine: String?
    public var projectionLine: String?
    public var powerLine: String?
    public var heatLine: String?
    public var sshLine: String?
    public var lastSessionLine: String?
    public var durationChips: [ChipPresentation]
    public var floorChips: [ChipPresentation]
    public var primaryButton: String?
    public var primaryEnabled: Bool
    public var footer: [String]
    public var customPreview: String?
    public var customError: String?
    public var installCommand: String?
    public var allowNotificationsButton: String?
    public var menuItems: [String]
    public var stopMenuItems: [String]
    public var quitVisible: Bool
    public var voiceOverLabel: String

    public init(
        kind: PanelStateKind, title: String, subtitle: String? = nil,
        countdown: String? = nil, leftUntil: String? = nil, progress: Double? = nil,
        batteryLine: String? = nil, projectionLine: String? = nil, powerLine: String? = nil,
        heatLine: String? = nil, sshLine: String? = nil, lastSessionLine: String? = nil,
        durationChips: [ChipPresentation] = [], floorChips: [ChipPresentation] = [],
        primaryButton: String? = nil, primaryEnabled: Bool = false, footer: [String] = [],
        customPreview: String? = nil, customError: String? = nil, installCommand: String? = nil,
        allowNotificationsButton: String? = nil, menuItems: [String] = [],
        stopMenuItems: [String] = [], quitVisible: Bool = true, voiceOverLabel: String = ""
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.countdown = countdown
        self.leftUntil = leftUntil
        self.progress = progress
        self.batteryLine = batteryLine
        self.projectionLine = projectionLine
        self.powerLine = powerLine
        self.heatLine = heatLine
        self.sshLine = sshLine
        self.lastSessionLine = lastSessionLine
        self.durationChips = durationChips
        self.floorChips = floorChips
        self.primaryButton = primaryButton
        self.primaryEnabled = primaryEnabled
        self.footer = footer
        self.customPreview = customPreview
        self.customError = customError
        self.installCommand = installCommand
        self.allowNotificationsButton = allowNotificationsButton
        self.menuItems = menuItems
        self.stopMenuItems = stopMenuItems
        self.quitVisible = quitVisible
        self.voiceOverLabel = voiceOverLabel
    }
}

public enum AppPresenter {
    private static let durationChoices: [(AppDurationChoice, String)] = [
        (.thirtyMinutes, Copy.App.durationThirty),
        (.oneHour, Copy.App.durationHour),
        (.twoHours, Copy.App.durationTwoHours),
        (.fourHours, Copy.App.durationFourHours),
        (.custom, Copy.App.custom),
    ]
    private static let floors = [10, 20, 30, 50]

    public static func statusItem(_ state: AppState) -> StatusItemPresentation {
        let isUnavailable = state.connection == .notInstalled || state.isProblem
        if isUnavailable {
            return StatusItemPresentation(
                glyph: "bird", countdown: nil, tint: .none, badge: .exclamationmark,
                tooltip: Copy.App.problemTitle, voiceOverLabel: Copy.App.problemTitle)
        }
        guard let snapshot = state.snapshot, snapshot.active, let session = snapshot.session else {
            return StatusItemPresentation(
                glyph: "bird", countdown: nil, tint: .none, badge: .none,
                tooltip: Copy.App.tooltipOff, voiceOverLabel: Copy.App.voiceOverOff())
        }
        let ending = snapshot.isEndingSoon(
            warnBefore: state.policy.warnBefore, floorGap: state.policy.warnFloorGap)
        let until = date(session.endsAt).map { clock($0, state: state) } ?? session.endsAt
        let label = Copy.App.tooltipOn(endsAt: until, floor: session.floorPercent)
        return StatusItemPresentation(
            glyph: "bird.fill", countdown: compactCountdown(session.remainingSeconds),
            tint: ending ? .orange : .none, badge: .none, tooltip: label,
            voiceOverLabel: Copy.App.voiceOverOn(endsAt: until, floor: session.floorPercent))
    }

    public static func panel(_ state: AppState) -> PanelPresentation {
        let kind = panelKind(state)
        let snapshot = state.snapshot
        let chips = durationChoices.map { choice, title in
            return ChipPresentation(
                title: title, selected: choice == state.selectedDuration,
                disabled: choice != .custom
                    && (choice.seconds.map { $0 < 60 || $0 > state.policy.maxDuration } ?? false))
        }
        let floorChips = floors.map { floor in
            ChipPresentation(
                title: "\(floor)%", selected: state.selectedFloor == floor,
                disabled: floor < state.policy.minFloor || floor > 95)
        }
        let custom = customPresentation(state)
        let active = snapshot?.active == true
        let session = snapshot?.session
        let endsAt = session.flatMap { date($0.endsAt) }
        let endClock = endsAt.map { clock($0, state: state) }
        let selectedEndClock = state.selectedDurationSeconds.map {
            clock(state.now.addingTimeInterval($0), state: state)
        }
        let batteryLine = batteryLine(snapshot: snapshot, session: session)
        let projectionLine = snapshot?.projectedEnd.flatMap { value in
            date(value.at).map { Copy.App.projection(at: clock($0, state: state)) }
        }
        let powerLine = snapshot.map { value in
            Copy.App.powerLine(
                isOnAC: value.battery.onAC, isCharging: value.battery.charging,
                lidState: value.lid)
        }
        let heatLine = snapshot.map { Copy.App.heat($0.thermal) }
        let sshLine: String? = snapshot.flatMap { value in
            guard !value.sshSessions.isEmpty else { return nil }
            return value.sshSessions.map { item in
                item.count > 1 ? "\(item.host) (\(item.count))" : item.host
            }.joined(separator: ", ")
        }
        let last = snapshot?.last.map { lastSessionLine($0, state: state) }
        let duration = session?.remainingSeconds
        let progress = session.map(progressFraction)
        let blockedCopy = snapshot?.battery.percent.map {
            String(format: Copy.App.blockedStart, $0)
        }
        let title: String
        let subtitle: String?
        var footer: [String] = []
        var primaryEnabled = false
        var primaryButton: String?
        var installCommand: String?
        var allowNotifications: String?
        switch kind {
        case .off:
            title = Copy.App.title
            subtitle = Copy.App.offHeading
            if let endClock = selectedEndClock {
                footer.append(
                    Copy.App.endsAt(
                        end: endClock, floor: session?.floorPercent ?? state.selectedFloor))
            }
            footer.append(Copy.App.startFooter)
            primaryButton = Copy.App.start
            primaryEnabled = state.canStart
        case .customEntry:
            title = Copy.App.title
            subtitle = Copy.App.offHeading
            if let endClock = selectedEndClock {
                footer.append(Copy.App.endsAt(end: endClock, floor: state.selectedFloor))
            }
            footer.append(Copy.App.startFooter)
            primaryButton = Copy.App.start
            primaryEnabled = state.canStart
        case .belowFloor:
            title = Copy.App.title
            subtitle = Copy.App.offHeading
            footer = [blockedCopy ?? Copy.App.customDurationInvalid]
            primaryButton = Copy.App.start
        case .notInstalled:
            title = Copy.App.notInstalledTitle
            subtitle = Copy.App.problemTitle
            installCommand = Copy.App.installCommand
            footer = [Copy.App.installCommand]
        case .on, .endingSoon:
            title = Copy.App.activeHeading
            subtitle = nil
            primaryButton = Copy.App.stopMenu
            primaryEnabled = true
            footer = [Copy.App.extendThirty, Copy.App.extendSixty]
        case .problem:
            title = Copy.App.problemTitle
            subtitle = snapshot?.problem?.message
            installCommand = Copy.App.installCommand
            footer = [snapshot?.problem?.hint ?? Copy.App.installCommand]
        case .firstRun:
            title = Copy.App.firstRunTitle
            subtitle = Copy.App.firstRunBody
            if state.authorization == .unknown || state.authorization == .notDetermined {
                allowNotifications = Copy.App.allowNotifications
            }
            primaryButton = Copy.App.start
            primaryEnabled = state.canStart
            footer = [Copy.App.startFooter]
        }
        if let configError = state.configError {
            footer.append(Copy.App.configError(configError))
        }
        let voiceOver = statusItem(state).voiceOverLabel
        return PanelPresentation(
            kind: kind, title: title, subtitle: subtitle,
            countdown: duration.map { Format.countdown($0, includeSeconds: true) },
            leftUntil: endClock.map { "\(Copy.App.leftUntil) \($0)" }, progress: progress,
            batteryLine: batteryLine, projectionLine: projectionLine, powerLine: powerLine,
            heatLine: heatLine, sshLine: sshLine, lastSessionLine: last,
            durationChips: chips, floorChips: floorChips, primaryButton: primaryButton,
            primaryEnabled: primaryEnabled, footer: footer, customPreview: custom.preview,
            customError: custom.error, installCommand: installCommand,
            allowNotificationsButton: allowNotifications,
            menuItems: [
                Copy.App.recentSessions, Copy.App.openConfig, Copy.App.about, Copy.App.quit,
            ],
            stopMenuItems: [Copy.App.stop, Copy.App.stopAndSleep], quitVisible: !active,
            voiceOverLabel: voiceOver)
    }

    public static func textDump(
        panel fixtures: [(String, AppState)], status statuses: [(String, AppState)]
    ) -> String {
        var lines = ["PANEL PRESENTATIONS"]
        for (name, state) in fixtures {
            let value = panel(state)
            lines.append("\n[\(name)] \(value.kind.rawValue)")
            lines.append("title=\(value.title)")
            lines.append("subtitle=\(value.subtitle ?? "—")")
            lines.append("countdown=\(value.countdown ?? "—")")
            lines.append("leftUntil=\(value.leftUntil ?? "—")")
            lines.append("progress=\(value.progress.map { String(format: "%.3f", $0) } ?? "—")")
            lines.append("battery=\(value.batteryLine ?? "—")")
            lines.append("projection=\(value.projectionLine ?? "—")")
            lines.append("power=\(value.powerLine ?? "—")")
            lines.append("heat=\(value.heatLine ?? "—")")
            lines.append("ssh=\(value.sshLine ?? "—")")
            lines.append("last=\(value.lastSessionLine ?? "—")")
            lines.append("durations=\(value.durationChips.map(chipText).joined(separator: " | "))")
            lines.append("floors=\(value.floorChips.map(chipText).joined(separator: " | "))")
            lines.append(
                "button=\(value.primaryButton ?? "—") [\(value.primaryEnabled ? "enabled" : "disabled")]"
            )
            lines.append("footer=\(value.footer.joined(separator: " / "))")
            lines.append("custom=\(value.customPreview ?? "—")")
            lines.append("customError=\(value.customError ?? "—")")
            lines.append("install=\(value.installCommand ?? "—")")
            lines.append("allow=\(value.allowNotificationsButton ?? "—")")
            lines.append("menu=\(value.menuItems.joined(separator: " | "))")
            lines.append("stopMenu=\(value.stopMenuItems.joined(separator: " | "))")
            lines.append("quitVisible=\(value.quitVisible)")
            lines.append("voiceOver=\(value.voiceOverLabel)")
        }
        lines.append("\nSTATUS ITEM PRESENTATIONS")
        for (name, state) in statuses {
            let value = statusItem(state)
            lines.append(
                "\n[\(name)] glyph=\(value.glyph) countdown=\(value.countdown ?? "—") tint=\(value.tint.rawValue) badge=\(value.badge.rawValue)"
            )
            lines.append("tooltip=\(value.tooltip)")
            lines.append("voiceOver=\(value.voiceOverLabel)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func panelKind(_ state: AppState) -> PanelStateKind {
        if state.connection == .notInstalled { return .notInstalled }
        if state.isProblem { return .problem }
        if state.snapshot?.active == true {
            return state.snapshot?.isEndingSoon(
                warnBefore: state.policy.warnBefore, floorGap: state.policy.warnFloorGap) == true
                ? .endingSoon : .on
        }
        if state.blockedStart { return .belowFloor }
        if !state.firstRunDone { return .firstRun }
        if state.selectedDuration == .custom { return .customEntry }
        return .off
    }

    private static func batteryLine(snapshot: StateSnapshot?, session: SessionSnapshot?) -> String?
    {
        guard let battery = snapshot?.battery else { return nil }
        let percent = battery.percent.map { "\($0)%" } ?? Copy.App.unknownBattery
        guard let session else {
            let power =
                battery.onAC
                ? (battery.charging ? Copy.App.onACCharging : Copy.App.onAC)
                : Copy.App.onBattery
            return "\(percent)\(Copy.App.powerSeparator)\(power)"
        }
        return Copy.App.batteryLine(percent: battery.percent, floor: session.floorPercent)
    }

    private static func progressFraction(session: SessionSnapshot) -> Double {
        guard let startedAt = session.startedAt.flatMap(date), let endedAt = date(session.endsAt)
        else {
            return min(max(session.remainingSeconds / (8 * 60 * 60), 0), 1)
        }
        let total = max(endedAt.timeIntervalSince(startedAt), session.remainingSeconds)
        guard total > 0 else { return 0 }
        return min(max(session.remainingSeconds / total, 0), 1)
    }

    private static func customPresentation(_ state: AppState) -> (
        valid: Bool, preview: String?, error: String?
    ) {
        guard state.selectedDuration == .custom, !state.customDurationText.isEmpty else {
            return (state.selectedDuration != .custom, nil, nil)
        }
        guard
            let duration = try? DurationParser.parse(
                state.customDurationText, now: state.now, calendar: state.environment.calendar)
        else { return (false, nil, Copy.App.customDurationInvalid) }
        guard duration >= 60 else { return (false, nil, Copy.App.customDurationTooShort) }
        guard duration <= state.policy.maxDuration else {
            return (false, nil, Copy.App.customDurationTooLong)
        }
        return (
            true,
            Copy.App.customPreview(
                end: clock(state.now.addingTimeInterval(duration), state: state)), nil
        )
    }

    private static func lastSessionLine(_ value: LastSessionSnapshot, state: AppState) -> String {
        let reason = value.reason
        let slept = value.slept.map { $0 ? Copy.App.slept : Copy.App.didNotSleep }
        if let start = date(value.startedAt), let end = date(value.endedAt) {
            let range = Format.sessionRange(
                started: start, ended: end, locale: state.environment.locale,
                timeZone: state.environment.timeZone, calendar: state.environment.calendar)
            return Copy.App.lastSession(range: range, reason: reason, slept: slept)
        }
        return Copy.App.lastSession(reason: reason, slept: slept)
    }

    private static func chipText(_ value: ChipPresentation) -> String {
        "\(value.selected ? "●" : "")\(value.title)\(value.disabled ? " (disabled)" : "")"
    }

    private static func compactCountdown(_ seconds: TimeInterval) -> String {
        let wholeMinutes = max(Int(seconds.rounded(.down)) / 60, 0)
        return "\(wholeMinutes / 60):\(String(format: "%02d", wholeMinutes % 60))"
    }

    private static func clock(_ value: Date, state: AppState) -> String {
        Format.clock(
            value, locale: state.environment.locale, timeZone: state.environment.timeZone,
            calendar: state.environment.calendar)
    }

    private static func date(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let parsed = formatter.date(from: value) { return parsed }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }
}
