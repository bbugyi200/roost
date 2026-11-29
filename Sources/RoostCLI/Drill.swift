import Foundation
import RoostCore
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - Attestation

public struct DrillStep: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var passed: Bool
    public var detail: String?

    public init(id: String, title: String, passed: Bool, detail: String? = nil) {
        self.id = id
        self.title = title
        self.passed = passed
        self.detail = detail
    }
}

/// One line of `~/.local/state/roost/drills.jsonl`.
public struct DrillAttestation: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var at: String
    public var host: String
    public var osVersion: String
    public var osBuild: String?
    public var roostVersion: String
    public var sessionID: String?
    public var steps: [DrillStep]
    public var passed: Bool

    public init(
        at: String, host: String, osVersion: String, osBuild: String?, roostVersion: String,
        sessionID: String?, steps: [DrillStep]
    ) {
        self.schemaVersion = 1
        self.at = at
        self.host = host
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.roostVersion = roostVersion
        self.sessionID = sessionID
        self.steps = steps
        self.passed = !steps.isEmpty && steps.allSatisfy(\.passed)
    }

    public var failedSteps: [String] { steps.filter { !$0.passed }.map(\.title) }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case at
        case host
        case osVersion = "os_version"
        case osBuild = "os_build"
        case roostVersion = "roost_version"
        case sessionID = "session_id"
        case steps
        case passed
    }
}

public enum DrillLog {
    /// `$XDG_STATE_HOME/roost/drills.jsonl`, else `~/.local/state/roost/drills.jsonl`.
    public static func path(environment: [String: String], homeDirectory: String) -> String {
        let base: URL
        if let state = environment["XDG_STATE_HOME"], state.hasPrefix("/") {
            base = URL(fileURLWithPath: state, isDirectory: true)
        } else {
            base = URL(fileURLWithPath: homeDirectory, isDirectory: true)
                .appendingPathComponent(".local/state", isDirectory: true)
        }
        return base.appendingPathComponent("roost/drills.jsonl", isDirectory: false).path
    }

    /// The newest parseable attestation, or nil.
    public static func latest(at path: String) -> DrillAttestation? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let decoder = JSONDecoder()
        for line in text.split(separator: "\n").reversed() {
            if let value = try? decoder.decode(DrillAttestation.self, from: Data(line.utf8)) {
                return value
            }
        }
        return nil
    }

    public static func append(_ attestation: DrillAttestation, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(attestation)
        data.append(0x0A)
        if FileManager.default.fileExists(atPath: path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - pmset log

public struct PmsetEvent: Equatable, Sendable {
    public var date: Date
    public var kind: String
    public var message: String

    public init(date: Date, kind: String, message: String) {
        self.date = date
        self.kind = kind
        self.message = message
    }
}

public enum PmsetLog {
    /// Parses `pmset -g log` rows such as
    /// `2026-11-29 12:26:56 -0500 Sleep               \tEntering Sleep state …`.
    public static func parse(_ text: String) -> [PmsetEvent] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var events: [PmsetEvent] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            guard line.count > 26, line.first?.isNumber == true else { continue }
            let stamp = String(line.prefix(25))
            guard let date = formatter.date(from: stamp) else { continue }
            let rest = line.dropFirst(26)
            let kind: String
            let message: String
            if let tab = rest.firstIndex(of: "\t") {
                kind = rest[..<tab].trimmingCharacters(in: .whitespaces)
                message = rest[rest.index(after: tab)...].trimmingCharacters(in: .whitespaces)
            } else {
                kind = rest.trimmingCharacters(in: .whitespaces)
                message = ""
            }
            events.append(PmsetEvent(date: date, kind: kind, message: message))
        }
        return events
    }

    /// `Entering Sleep state due to 'Software Sleep pid=98481':Using Batt…` →
    /// `Software Sleep`.
    public static func reason(_ message: String) -> String {
        guard let open = message.range(of: "due to '") else {
            return String(message.prefix(60))
        }
        let rest = message[open.upperBound...]
        let quoted = rest.prefix { $0 != "'" }
        let words = quoted.split(separator: " ").filter { !$0.contains("=") }
        return words.isEmpty ? String(quoted) : words.joined(separator: " ")
    }
}

// MARK: - Seams

public protocol DrillTerminal: Sendable {
    func write(_ text: String)
    func readLine() -> String?
}

public protocol DrillHost: Sendable {
    var hostName: String { get }
    func now() -> Date
    func sleep(_ seconds: TimeInterval)
    func pmsetLog() -> String?
    func attestationPath(environment: [String: String]) -> String
}

struct StandardDrillTerminal: DrillTerminal {
    func write(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    func readLine() -> String? {
        Swift.readLine(strippingNewline: true)
    }
}

struct SystemDrillHost: DrillHost {
    var hostName: String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return "this-mac" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let name = String(decoding: bytes, as: UTF8.self)
        return name.split(separator: ".").first.map(String.init) ?? name
    }

    func now() -> Date { Date() }

    func sleep(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    func pmsetLog() -> String? {
        guard let result = ProcessCapture.run(["/usr/bin/pmset", "-g", "log"], timeout: 30),
            result.status == 0, !result.timedOut
        else { return nil }
        return result.stdout
    }

    func attestationPath(environment: [String: String]) -> String {
        DrillLog.path(environment: environment, homeDirectory: NSHomeDirectory())
    }
}

// MARK: - Flow

public enum Drill {
    public static let sessionSeconds = 180
    static let pollInterval: TimeInterval = 2
    /// How long past the deadline an awake process waits before it calls the
    /// session overdue.
    static let overdueAfter: TimeInterval = 120
    /// How long after the end the drill waits for the log's sleep and wake rows.
    static let logWait: TimeInterval = 60

    struct Options {
        var yes: Bool
        var ascii: Bool
        var color: ColorWhen
    }

    static func run(_ options: Options, context: CLIContext) -> CLIResult {
        let theme = ThemePolicy.resolve(
            asciiFlag: options.ascii, color: options.color, environment: context.environment,
            stdoutIsTTY: context.stdoutIsTTY, width: context.terminalWidth)
        let render = RenderContext(
            theme: theme, locale: context.locale, timeZone: context.timeZone,
            config: context.config)
        if options.yes {
            return refusal(
                "roost drill never runs unattended", hint: "run roost drill without --yes",
                code: 2, theme: theme)
        }
        guard context.stdinIsTTY, context.stdoutIsTTY else {
            return refusal(
                "roost drill needs a terminal on stdin and stdout",
                hint: "open Terminal on the Mac and run roost drill", code: 1, theme: theme)
        }
        if let ssh = context.environment["SSH_CONNECTION"], !ssh.isEmpty {
            return refusal(
                "roost drill runs at the Mac, not over SSH",
                hint: "open Terminal on the Mac and run roost drill", code: 1, theme: theme)
        }
        let flow = DrillFlow(
            context: context, render: render, terminal: context.drillTerminal,
            host: context.drillHost)
        return CLIResult(exitCode: flow.run(), stdout: "")
    }

    private static func refusal(_ message: String, hint: String, code: Int32, theme: Theme)
        -> CLIResult
    {
        CLIResult(
            exitCode: code, stdout: "",
            stderr: "\(theme.line(theme.fail, message, role: .problem))\n\(theme.hint(hint))\n")
    }
}

private struct DrillFlow {
    var context: CLIContext
    var render: RenderContext
    var terminal: any DrillTerminal
    var host: any DrillHost

    private var theme: Theme { render.theme }

    func run() -> Int32 {
        say(
            theme.line(theme.on, "roost drill\(theme.separator)a guided closed-lid test", role: .on)
        )
        say(
            theme.paint(
                "   roost arms a 3-minute session. You close the lid, the timer ends it,", .dim))
        say(
            theme.paint(
                "   and the Mac sleeps. Then you open the lid and confirm the lock screen.", .dim))
        say(theme.paint("   Keep the Mac on a desk, not in a bag.", .dim))
        say("")
        let name = host.hostName
        terminal.write("   type this Mac's name (\(name)) to begin: ")
        guard let typed = terminal.readLine(),
            typed.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame
        else {
            say(
                theme.line(
                    theme.fail, "that isn't this Mac's name; nothing was started", role: .problem))
            return 1
        }

        // 1. Preflight.
        let facts = context.doctorFacts.gather(
            client: context.client, environment: context.environment, now: host.now())
        let report = Doctor.report(
            facts, locale: context.locale, timeZone: context.timeZone, includeProof: false)
        if !report.ok {
            terminal.write(Renderer.doctor(report, context: render))
            say(
                theme.line(
                    theme.fail, "fix the problems above, then run roost drill again", role: .problem
                ))
            return 1
        }
        guard let snapshot = facts.snapshot else {
            say(theme.line(theme.fail, "roostd didn't answer", role: .problem))
            return 1
        }
        if snapshot.active {
            say(theme.line(theme.fail, "a session is already running", role: .problem))
            say(theme.hint("roost off, then roost drill"))
            return 1
        }
        if snapshot.lid != "open" {
            say(theme.line(theme.fail, "the lid must be open to start the drill", role: .problem))
            return 1
        }
        let warnings = report.counts.warn
        say(
            theme.line(
                theme.ok,
                "preflight\(theme.separator)roost doctor found no problems"
                    + (warnings > 0 ? " (\(warnings) warning\(warnings == 1 ? "" : "s"))" : ""),
                role: .on))

        // 2. Arm.
        let request = Request(
            operation: .on, durationSeconds: Drill.sessionSeconds,
            floorPercent: context.config.defaultFloor, origin: "cli")
        let armed: Response
        do {
            armed = try context.client.send(request)
        } catch {
            say(theme.line(theme.fail, "roostd didn't answer: \(error)", role: .problem))
            return 1
        }
        if let error = armed.error {
            terminal.write(Renderer.refusal(error, context: render))
            return 1
        }
        guard armed.state.active, let session = armed.state.session else {
            say(theme.line(theme.fail, "the drill session didn't start", role: .problem))
            return 1
        }
        let startedAt = session.startedAt.flatMap(Date.parseISO) ?? host.now()
        let endsAt = Date.parseISO(session.endsAt) ?? startedAt.addingTimeInterval(180)
        let endClock = clock(endsAt)
        let openClock = clock(endsAt.addingTimeInterval(60))
        say(
            theme.line(
                theme.on, "drill session armed\(theme.separator)ends at \(endClock)", role: .on))
        say(
            theme.hint(
                "close the lid now. Open it again after \(openClock), once the Mac has slept."))
        say(theme.paint("   this terminal pauses while the Mac sleeps. Ctrl-C leaves the", .dim))
        say(theme.paint("   3-minute session to end on its own; roost off ends it now.", .dim))

        // 3. Wait for the end.
        let wait = waitForEnd(sessionID: session.id, endsAt: endsAt)
        if wait.overdue {
            say(
                theme.line(
                    theme.fail, "the session didn't end on time; stopping it", role: .problem))
            _ = try? context.client.send(Request(operation: .off, sleep: .auto))
        }

        // 4. Verdict.
        say(theme.paint("   reading roost log and pmset -g log…", .dim))
        let row = waitForLogRow(sessionID: session.id)
        let events = host.pmsetLog().map(PmsetLog.parse)
        var steps = verdict(
            row: row, sawLidClosed: wait.sawLidClosed, events: events, startedAt: startedAt)
        for step in steps { say(stepLine(step)) }
        let lock = askLockScreen()
        steps.append(lock)
        say(stepLine(lock))

        // 5. Attest.
        let attestation = DrillAttestation(
            at: iso(host.now()), host: host.hostName, osVersion: facts.osVersion ?? "unknown",
            osBuild: facts.osBuild, roostVersion: RoostCLI.version, sessionID: session.id,
            steps: steps)
        let path = host.attestationPath(environment: context.environment)
        var saved = "saved to \(displayPath(path))"
        do {
            try DrillLog.append(attestation, to: path)
        } catch {
            saved = "couldn't save the attestation: \(error)"
        }
        say("")
        if attestation.passed {
            say(theme.line(theme.ok, "drill passed\(theme.separator)\(saved)", role: .on))
            return 0
        }
        say(theme.line(theme.fail, "drill failed\(theme.separator)\(saved)", role: .problem))
        say(theme.hint("see docs/troubleshooting.md, then roost drill again"))
        return 1
    }

    private struct WaitResult {
        var sawLidClosed = false
        var overdue = false
    }

    private func waitForEnd(sessionID: String, endsAt: Date) -> WaitResult {
        var result = WaitResult()
        var unreachableSince: Date?
        while true {
            host.sleep(Drill.pollInterval)
            let now = host.now()
            guard let response = try? context.client.send(Request(operation: .status)),
                response.state.daemon.reachable
            else {
                let since = unreachableSince ?? now
                unreachableSince = since
                if now.timeIntervalSince(since) > 60 {
                    say(theme.line(theme.fail, "roostd stopped answering", role: .problem))
                    return result
                }
                continue
            }
            unreachableSince = nil
            let state = response.state
            guard state.active, state.session?.id == sessionID else { return result }
            if state.lid == "closed", !result.sawLidClosed {
                result.sawLidClosed = true
                say(
                    theme.paint(
                        "   lid closed\(theme.separator)holding awake until \(clock(endsAt))", .dim)
                )
            }
            if now.timeIntervalSince(endsAt) > Drill.overdueAfter {
                result.overdue = true
                return result
            }
        }
    }

    private func waitForLogRow(sessionID: String) -> SessionLogEntry? {
        let deadline = host.now().addingTimeInterval(Drill.logWait)
        var latest: SessionLogEntry?
        while true {
            if let response = try? context.client.send(Request(operation: .log, limit: 5)),
                let row = response.log?.first(where: { $0.id == sessionID })
            {
                latest = row
                let settled = row.sleep != "requested" || row.wokeAt != nil
                if settled { return row }
            }
            if host.now() >= deadline { return latest }
            host.sleep(Drill.pollInterval)
        }
    }

    private func verdict(
        row: SessionLogEntry?, sawLidClosed: Bool, events: [PmsetEvent]?, startedAt: Date
    ) -> [DrillStep] {
        let endedAt = row.flatMap { Date.parseISO($0.endedAt) }
        let sleeps = events?.filter { $0.kind == "Sleep" } ?? []
        let wakes = events?.filter { $0.kind == "Wake" || $0.kind == "DarkWake" } ?? []

        // Held awake: the lid closed during the session and no sleep before the end.
        var held = DrillStep(
            id: "held_awake", title: "held awake with the lid closed", passed: false)
        if !sawLidClosed {
            held.detail = "the lid never closed during the session"
        } else if let endedAt {
            let early = sleeps.filter {
                $0.date >= startedAt && $0.date < endedAt.addingTimeInterval(-1)
            }
            if let first = early.first {
                held.detail =
                    "slept at \(clock(first.date)) before the timer (\(PmsetLog.reason(first.message)))"
            } else {
                held.passed = true
                held.detail =
                    events == nil
                    ? "pmset -g log unavailable; lid seen closed"
                    : "no sleep until the timer ended"
            }
        } else {
            held.detail = "the session has no log row"
        }

        var timer = DrillStep(id: "ended_by_timer", title: "ended by the timer", passed: false)
        if let row {
            timer.passed = row.reasonCode == "deadline"
            timer.detail =
                timer.passed
                ? endedAt.map { "at \(clock($0))" } : "ended instead with: \(row.reason)"
        } else {
            timer.detail = "the session has no log row"
        }

        var slept = DrillStep(
            id: "sleep_confirmed", title: "sleep requested and confirmed", passed: false)
        if let row {
            let confirmed = row.sleep == "confirmed"
            let sleepAfterEnd = endedAt.flatMap { end in
                sleeps.first { $0.date >= end.addingTimeInterval(-1) }
            }
            slept.passed = confirmed && (events == nil || sleepAfterEnd != nil)
            if let sleepAfterEnd {
                slept.detail =
                    "pmset: \(PmsetLog.reason(sleepAfterEnd.message)) at \(clock(sleepAfterEnd.date))"
            } else {
                slept.detail = "roost log: sleep \(row.sleep ?? "unknown")"
            }
        } else {
            slept.detail = "the session has no log row"
        }

        var woke = DrillStep(id: "woke_on_open", title: "woke when the lid opened", passed: false)
        let sleepAfterEnd = endedAt.flatMap { end in
            sleeps.first { $0.date >= end.addingTimeInterval(-1) }
        }
        let wakeAfterSleep = sleepAfterEnd.flatMap { sleep in wakes.first { $0.date > sleep.date } }
        if let wokeAt = row?.wokeAt.flatMap(Date.parseISO) {
            woke.passed = true
            woke.detail = "at \(clock(wokeAt))"
        } else if let wakeAfterSleep {
            woke.passed = true
            woke.detail = "pmset: wake at \(clock(wakeAfterSleep.date))"
        } else {
            woke.detail = "no wake was recorded after the sleep"
        }
        return [held, timer, slept, woke]
    }

    private func askLockScreen() -> DrillStep {
        while true {
            terminal.write("   did the lock screen appear when you opened the lid? [y/n] ")
            guard
                let answer = terminal.readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
            else {
                return DrillStep(
                    id: "lock_screen", title: "the lock screen appeared", passed: false,
                    detail: "no answer")
            }
            if answer == "y" || answer == "yes" {
                return DrillStep(id: "lock_screen", title: "the lock screen appeared", passed: true)
            }
            if answer == "n" || answer == "no" {
                return DrillStep(
                    id: "lock_screen", title: "the lock screen appeared", passed: false,
                    detail: "you saw no lock screen")
            }
        }
    }

    private func stepLine(_ step: DrillStep) -> String {
        var text = step.title
        if let detail = step.detail { text += theme.paint("\(theme.separator)\(detail)", .dim) }
        return step.passed
            ? theme.line(theme.ok, text, role: .on) : theme.line(theme.fail, text, role: .problem)
    }

    private func say(_ line: String) {
        terminal.write(line + "\n")
    }

    private func clock(_ date: Date) -> String {
        Format.clock(
            date, locale: render.locale, timeZone: render.timeZone, calendar: render.calendar)
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func displayPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        guard !home.isEmpty, path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
