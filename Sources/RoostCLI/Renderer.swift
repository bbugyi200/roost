import Foundation
import RoostCore
import RoostIPC

public struct RenderContext: Sendable {
    public var theme: Theme
    public var locale: Locale
    public var timeZone: TimeZone
    public var config: Config

    public init(theme: Theme, locale: Locale, timeZone: TimeZone, config: Config) {
        self.theme = theme
        self.locale = locale
        self.timeZone = timeZone
        self.config = config
    }

    public var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }
}

public enum Renderer {
    public static func status(_ snapshot: StateSnapshot, context: RenderContext) -> String {
        let base: String
        if !snapshot.daemon.reachable {
            base = notRunning(context: context)
        } else if snapshot.active, let session = snapshot.session {
            base = onStatus(snapshot: snapshot, session: session, context: context)
        } else {
            base = offStatus(snapshot, context: context)
        }
        guard let problem = snapshot.problem else { return base }
        let theme = context.theme
        return base + theme.line(theme.fail, problem.message, role: .problem) + "\n"
            + theme.hint(problem.hint) + "\n"
    }

    public static func compact(_ snapshot: StateSnapshot, context: RenderContext) -> String {
        let theme = context.theme
        if !snapshot.daemon.reachable {
            return "off\(theme.separator)daemon unreachable"
        }
        if snapshot.active, let session = snapshot.session {
            let remaining = Format.durationWords(session.remainingSeconds)
            let until = clock(session.endsAt, context: context) ?? session.endsAt
            let battery = snapshot.battery.percent.map { "\($0)%" } ?? "unknown"
            return
                "on \(remaining) until \(until)\(theme.separator)battery \(battery)\(theme.separator)lid \(snapshot.lid)"
        }
        let battery = snapshot.battery.percent.map { "\($0)%" } ?? "unknown"
        return "off\(theme.separator)battery \(battery)\(theme.separator)lid \(snapshot.lid)"
    }

    public static func onStarted(_ snapshot: StateSnapshot, context: RenderContext) -> String {
        let theme = context.theme
        guard let session = snapshot.session else {
            return status(snapshot, context: context)
        }
        let until = clock(session.endsAt, context: context) ?? session.endsAt
        let remaining = Format.durationWords(session.remainingSeconds)
        let lines = [
            theme.line(
                theme.on, "roost is on\(theme.separator)awake with the lid closed", role: .on),
            theme.paint(
                "   until \(until) (\(remaining)) or \(session.floorPercent)% battery, whichever comes first",
                .dim),
            theme.labeled("battery", batterySummary(snapshot, context: context)),
            theme.hint(
                "close the lid now\(theme.separator)roost extend 30m\(theme.separator)roost off"),
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    public static func offAccepted(_ snapshot: StateSnapshot, context: RenderContext) -> String {
        let theme = context.theme
        var lines = [
            theme.line(theme.on, "stopping\(theme.separator)normal sleep is back", role: .on)
        ]
        if snapshot.lid == "closed" {
            lines.append(
                theme.paint(
                    "   the Mac sleeps in a few seconds; this SSH connection will drop", .dim))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func refusal(_ error: IPCError, context: RenderContext) -> String {
        let theme = context.theme
        return
            "\(theme.line(theme.fail, firstLowercased(error.message), role: .problem))\n\(theme.hint(firstLowercased(error.hint)))\n"
    }

    public static func notRunning(context: RenderContext) -> String {
        let theme = context.theme
        return
            "\(theme.line(theme.fail, "roost isn't running on this Mac", role: .problem))\n\(theme.hint("sudo roost install"))\n"
    }

    public static func log(_ entries: [SessionLogEntry], context: RenderContext) -> String {
        let theme = context.theme
        if entries.isEmpty {
            return theme.paint("   no sessions recorded", .dim) + "\n"
        }
        return entries.map { "   \(formatLog($0, context: context))" }.joined(separator: "\n")
            + "\n"
    }

    public static func configShow(
        _ config: Config, path: String, exists: Bool, context: RenderContext
    )
        -> String
    {
        let theme = context.theme
        let rows: [(String, String, String)] = [
            (
                "default_duration", config.defaultDuration,
                config.source(for: "default_duration").displayName
            ),
            (
                "default_floor", "\(config.defaultFloor)",
                config.source(for: "default_floor").displayName
            ),
            ("max_duration", config.maxDuration, config.source(for: "max_duration").displayName),
            ("min_floor", "\(config.minFloor)", config.source(for: "min_floor").displayName),
            ("warn_before", config.warnBefore, config.source(for: "warn_before").displayName),
            (
                "warn_floor_gap", "\(config.warnFloorGap)",
                config.source(for: "warn_floor_gap").displayName
            ),
            (
                "thermal_stop", config.thermalStop.rawValue,
                config.source(for: "thermal_stop").displayName
            ),
            (
                "max_battery_temp_c", Format.temperature(config.maxBatteryTemperatureC),
                config.source(for: "max_battery_temp_c").displayName
            ),
            (
                "lid_close_sound", config.lidCloseSound ? "true" : "false",
                config.source(for: "lid_close_sound").displayName
            ),
            (
                "hooks.on_start", config.hooks.onStart,
                config.source(for: "hooks.on_start").displayName
            ),
            ("hooks.on_warn", config.hooks.onWarn, config.source(for: "hooks.on_warn").displayName),
            ("hooks.on_stop", config.hooks.onStop, config.source(for: "hooks.on_stop").displayName),
        ]
        let keyWidth = max(rows.map(\.0.count).max() ?? 0, 20)
        let valueWidth = max(rows.map(\.1.count).max() ?? 0, 8)
        var lines = [
            theme.paint(
                "   \(exists ? path : "\(path)  (missing; built-in defaults)")",
                .dim)
        ]
        for (key, value, source) in rows {
            let keyColumn = key.padding(toLength: keyWidth, withPad: " ", startingAt: 0)
            let valueColumn = value.padding(toLength: valueWidth, withPad: " ", startingAt: 0)
            lines.append("   \(keyColumn)  \(valueColumn)  \(source)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func alreadyConverged(context: RenderContext) -> String {
        context.theme.line(context.theme.ok, Copy.alreadyConverged(), role: .on) + "\n"
    }

    public static func notice(_ message: String, context: RenderContext) -> String {
        let theme = context.theme
        return theme.line(theme.warning, firstLowercased(message), role: .ending) + "\n"
    }

    public static func installPlan(
        _ plan: InstallPlan, sudoArgv: [String], showSudo: Bool, context: RenderContext
    ) -> String {
        let theme = context.theme
        let title = plan.kind == .install ? "roost install plan" : "roost uninstall plan"
        var lines = [
            theme.line(theme.ok, "\(title)\(theme.separator)\(plan.hash)", role: .on)
        ]
        for action in plan.actions {
            lines.append(contentsOf: actionLines(action, plan: plan, theme: theme))
        }
        if plan.kind == .install, plan.appSkipped {
            lines.append(theme.paint(Copy.installAppSkippedRoot(), .dim))
        }
        if plan.agentNextLogin {
            lines.append(theme.paint(Copy.installAgentNextLogin(), .dim))
        }
        if showSudo {
            lines.append(theme.hint(sudoArgv.joined(separator: " ")))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func actionLines(
        _ action: InstallAction, plan: InstallPlan, theme: Theme
    ) -> [String] {
        // Pad short verbs to the historical width; never truncate longer ones.
        let raw = action.kind.rawValue
        let verb =
            raw.count < 9 ? raw.padding(toLength: 9, withPad: " ", startingAt: 0) : raw
        switch action.kind {
        case .write:
            guard let path = action.path,
                let file = plan.files.first(where: { $0.path == path })
            else {
                return ["   \(verb) \(action.path ?? "")"]
            }
            var lines = [
                "   \(verb) \(path)  \(file.octalMode) \(ownerName(file.uid, file.gid))"
            ]
            if path.hasSuffix("policy.json") {
                lines.append(contentsOf: policyLines(plan, theme: theme))
            }
            return lines
        case .remove:
            return ["   \(verb) \(action.path ?? "")"]
        case .bootout, .kickstart:
            return ["   \(verb) \(action.label ?? "")\(domainSuffix(action, theme: theme))"]
        case .bootstrap:
            return [
                "   \(verb) \(action.label ?? "")  \(action.path ?? "")\(domainSuffix(action, theme: theme))"
            ]
        case .replaceBundle:
            return ["   \(verb) \(action.path ?? "")"]
        }
    }

    private static func domainSuffix(_ action: InstallAction, theme: Theme) -> String {
        guard let domain = action.domain else { return "" }
        return theme.paint("  \(domain)", .dim)
    }

    private static func policyLines(_ plan: InstallPlan, theme: Theme) -> [String] {
        let desired = plan.policy
        let observed = plan.observedPolicy
        func row(_ key: String, _ from: String?, _ to: String) -> String {
            if let from, from != to {
                return theme.paint("            \(key)  \(from) \(theme.arrow) \(to)", .dim)
            }
            return theme.paint("            \(key)  \(to)", .dim)
        }
        let maxTo = Format.durationWords(desired.maxDurationSeconds)
        let maxFrom = observed.map { Format.durationWords($0.maxDurationSeconds) }
        let floorTo = "\(desired.minFloorPercent)%"
        let floorFrom = observed.map { "\($0.minFloorPercent)%" }
        let ownerTo = desired.ownerUID.map { "\($0)" } ?? "none"
        let ownerFrom = observed.flatMap { $0.ownerUID.map { "\($0)" } }
        return [
            row("max_duration", maxFrom, maxTo),
            row("min_floor", floorFrom, floorTo),
            row("owner_uid", ownerFrom, ownerTo),
        ]
    }

    private static func ownerName(_ uid: UInt32, _ gid: UInt32) -> String {
        let user = uid == 0 ? "root" : "\(uid)"
        let group = gid == 0 ? "wheel" : "\(gid)"
        return "\(user):\(group)"
    }

    public static func usage(_ message: String, hint: String, context: RenderContext) -> String {
        let theme = context.theme
        return
            "\(theme.line(theme.fail, message, role: .problem))\n\(theme.hint(hint))\n"
    }

    private static func offStatus(_ snapshot: StateSnapshot, context: RenderContext) -> String {
        let theme = context.theme
        var lines = [
            theme.line(
                theme.off, "roost is off\(theme.separator)closing the lid sleeps the Mac",
                role: .dim),
            theme.labeled("battery", batterySummary(snapshot, context: context)),
        ]
        if let last = snapshot.last {
            lines.append(theme.labeled("last", formatLast(last, context: context)))
        }
        lines.append(
            theme.hint(
                "roost on            (defaults: \(context.config.defaultDuration), stop at \(context.config.defaultFloor)%)"
            ))
        return lines.joined(separator: "\n") + "\n"
    }

    private static func onStatus(
        snapshot: StateSnapshot, session: SessionSnapshot, context: RenderContext
    ) -> String {
        let theme = context.theme
        let remaining = Format.durationWords(session.remainingSeconds)
        let until = clock(session.endsAt, context: context) ?? session.endsAt
        let ending = snapshot.isEndingSoon()
        let role: Theme.Role = ending ? .ending : .on
        let started = session.startedAt.flatMap { clock($0, context: context) }
        let origin = originName(session.origin)
        let startNote: String
        if let started {
            startNote = "started \(started) from \(origin)"
        } else {
            startNote = "from \(origin)"
        }
        var lines = [
            theme.line(
                theme.on,
                "roost is on\(theme.separator)\(remaining) left\(theme.separator)until \(until)",
                role: role),
            "   \(theme.progressBar(fraction: remainingFraction(session)))  \(theme.paint(startNote, .dim))",
            theme.labeled(
                "battery", batteryOnSummary(snapshot, session: session, context: context)),
            theme.labeled("power", powerSummary(snapshot, theme: theme)),
        ]
        if let ssh = sshLine(snapshot.sshSessions) {
            lines.append(theme.labeled("ssh", ssh))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func batterySummary(
        _ snapshot: StateSnapshot, context: RenderContext
    ) -> String {
        let theme = context.theme
        let percent = snapshot.battery.percent.map { "\($0)%" } ?? "unknown"
        return [
            percent,
            powerSource(snapshot.battery),
            "lid \(snapshot.lid)",
            "thermal \(snapshot.thermal)",
        ].joined(separator: theme.separator)
    }

    private static func batteryOnSummary(
        _ snapshot: StateSnapshot, session: SessionSnapshot, context: RenderContext
    ) -> String {
        let theme = context.theme
        var parts = [snapshot.battery.percent.map { "\($0)%" } ?? "unknown"]
        parts.append("stops at \(session.floorPercent)%")
        if let projected = snapshot.projectedEnd, let at = clock(projected.at, context: context) {
            parts.append("\(theme.approx) \(at) at this rate")
        }
        return parts.joined(separator: theme.separator)
    }

    private static func powerSummary(_ snapshot: StateSnapshot, theme: Theme) -> String {
        [
            powerSource(snapshot.battery),
            "lid \(snapshot.lid)",
            "thermal \(snapshot.thermal)",
        ].joined(separator: theme.separator)
    }

    private static func powerSource(_ battery: BatterySnapshot) -> String {
        if battery.onAC {
            return battery.charging ? "on AC, charging" : "on AC"
        }
        return "on battery"
    }

    private static func sshLine(_ sessions: [SSHSessionSnapshot]) -> String? {
        guard !sessions.isEmpty else { return nil }
        return sessions.map { session in
            session.count > 1 ? "\(session.host) (\(session.count))" : session.host
        }.joined(separator: ", ")
    }

    private static func formatLast(_ last: LastSessionSnapshot, context: RenderContext) -> String {
        let theme = context.theme
        var parts: [String] = []
        if let started = parseDate(last.startedAt), let ended = parseDate(last.endedAt) {
            parts.append(
                Format.sessionRange(
                    started: started, ended: ended, locale: context.locale,
                    timeZone: context.timeZone, calendar: context.calendar
                ).replacingOccurrences(of: "–", with: theme.rangeDash))
        }
        parts.append(last.reason)
        if let slept = last.slept {
            parts.append(slept ? "slept" : "did not sleep")
        }
        return parts.joined(separator: theme.separator)
    }

    private static func formatLog(_ entry: SessionLogEntry, context: RenderContext) -> String {
        formatLast(
            LastSessionSnapshot(
                startedAt: entry.startedAt, endedAt: entry.endedAt, reason: entry.reason,
                slept: entry.slept),
            context: context)
    }

    private static func remainingFraction(_ session: SessionSnapshot) -> Double {
        let remaining = max(session.remainingSeconds, 0)
        if let startedAt = session.startedAt, let started = parseDate(startedAt),
            let ends = parseDate(session.endsAt)
        {
            let total = max(ends.timeIntervalSince(started), remaining)
            guard total > 0 else { return 0 }
            return min(remaining / total, 1)
        }
        return remaining > 0 ? 1 : 0
    }

    private static func originName(_ wire: String) -> String {
        SessionOrigin(wireValue: wire)?.displayName ?? wire
    }

    private static func clock(_ value: String, context: RenderContext) -> String? {
        parseDate(value).map {
            Format.clock(
                $0, locale: context.locale, timeZone: context.timeZone, calendar: context.calendar)
        }
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    private static func firstLowercased(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }
}
