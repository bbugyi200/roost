import Foundation
import RoostCore
import RoostIPC
import Testing

@testable import RoostCLI

struct DrillTests {
    private let locale = Locale(identifier: "en_US")
    private let timeZone = TimeZone(identifier: "America/New_York")!
    private let now = ISO8601DateFormatter().date(from: "2026-11-29T19:00:00Z")!

    private let pmset = """
        2026-11-29 14:00:30 -0500 Assertions          \tPID 371(powerd) Created PreventUserIdleSystemSleep
        2026-11-29 14:03:09 -0500 Sleep               \tEntering Sleep state due to 'Software Sleep pid=98481':Using Batt (Charge:70%) 4 secs
        2026-11-29 14:10:02 -0500 Wake                \tDarkWake to FullWake from Deep Idle [CDNVA] : due to UserActivity Assertion Using BATT (Charge:69%)
        not a log row
        """

    @Test func refusesYesTTYlessAndSSHBeforeAnyRequest() {
        let client = DrillClient(statuses: [snapshot(active: false)], log: [])
        let yes = drill(["drill", "--yes"], client: client, inputs: [])
        #expect(yes.result.exitCode == 2)
        #expect(yes.result.stderr.contains("roost drill never runs unattended"))
        #expect(yes.result.stderr.contains("→ run roost drill without --yes"))

        let piped = drill(["drill"], client: client, inputs: [], stdinTTY: false)
        #expect(piped.result.exitCode == 1)
        #expect(piped.result.stderr.contains("needs a terminal on stdin and stdout"))

        let ssh = drill(
            ["drill"], client: client, inputs: [],
            environment: ["SSH_CONNECTION": "100.87.31.114 50000 100.108.201.99 22"])
        #expect(ssh.result.exitCode == 1)
        #expect(ssh.result.stderr.contains("runs at the Mac, not over SSH"))
        #expect(client.operations.isEmpty)
        #expect(yes.terminal.output.isEmpty)
    }

    @Test func wrongHostNameStartsNothing() {
        let client = DrillClient(statuses: [snapshot(active: false)], log: [])
        let run = drill(["drill"], client: client, inputs: ["athena"])
        #expect(run.result.exitCode == 1)
        #expect(run.terminal.output.contains("that isn't this Mac's name; nothing was started"))
        #expect(!client.operations.contains("on"))
    }

    @Test func preflightProblemsStopBeforeArming() {
        let client = DrillClient(statuses: [snapshot(active: false)], log: [])
        var facts = DoctorTests().green()
        facts.remoteLogin = false
        let run = drill(["drill"], client: client, inputs: ["kellys-macbook-pro"], facts: facts)
        #expect(run.result.exitCode == 1)
        #expect(run.terminal.output.contains("✗ Remote Login is off"))
        #expect(run.terminal.output.contains("fix the problems above, then run roost drill again"))
        #expect(!client.operations.contains("on"))
    }

    @Test func passingDrillRecordsEveryStepAndAttests() throws {
        let client = DrillClient(
            statuses: [
                snapshot(active: true, lid: "open"), snapshot(active: true, lid: "closed"),
                snapshot(active: true, lid: "closed"), snapshot(active: false, lid: "open"),
            ],
            log: [
                logRow(sleep: "requested", woke: nil),
                logRow(sleep: "confirmed", woke: "2026-11-29T19:10:03Z"),
            ])
        let run = drill(["drill"], client: client, inputs: ["Kellys-MacBook-Pro", "maybe", "y"])
        #expect(run.result.exitCode == 0)
        let on = try #require(client.requests.first { $0.operation == .on })
        #expect(on.durationSeconds == 180)
        #expect(on.floorPercent == 20)
        #expect(on.origin == "cli")
        let saved = run.terminal.output.replacingOccurrences(
            of: #"saved to \S+drills\.jsonl"#, with: "saved to ~/.local/state/roost/drills.jsonl",
            options: .regularExpression)
        try assertGolden("drill-pass", saved)
        let attested = try #require(DrillLog.latest(at: run.host.path))
        #expect(attested.passed)
        #expect(attested.sessionID == "drill-1")
        #expect(attested.osVersion == "26.5")
        #expect(attested.host == "Kellys-MacBook-Pro")
        #expect(
            attested.steps.map(\.id) == [
                "held_awake", "ended_by_timer", "sleep_confirmed", "woke_on_open", "lock_screen",
            ])
    }

    @Test func lidThatNeverClosesFailsTheDrill() throws {
        let client = DrillClient(
            statuses: [snapshot(active: true, lid: "open"), snapshot(active: false, lid: "open")],
            log: [logRow(sleep: "skipped_lid_open", woke: nil)])
        let run = drill(
            ["drill"], client: client, inputs: ["Kellys-MacBook-Pro", "n"], pmset: "")
        #expect(run.result.exitCode == 1)
        let output = run.terminal.output
        #expect(output.contains("✗ held awake with the lid closed · the lid never closed"))
        #expect(output.contains("✓ ended by the timer"))
        #expect(
            output.contains("✗ sleep requested and confirmed · roost log: sleep skipped_lid_open"))
        #expect(output.contains("✗ the lock screen appeared · you saw no lock screen"))
        #expect(output.contains("✗ drill failed"))
        let saved = try #require(DrillLog.latest(at: run.host.path))
        #expect(!saved.passed)
        #expect(saved.failedSteps.contains("held awake with the lid closed"))
    }

    @Test func activeSessionOrRefusalStopsTheDrill() {
        let busy = DrillClient(statuses: [snapshot(active: true)], log: [])
        var facts = DoctorTests().green()
        facts.snapshot = snapshot(active: true)
        facts.flag = .on
        let running = drill(["drill"], client: busy, inputs: ["Kellys-MacBook-Pro"], facts: facts)
        #expect(running.result.exitCode == 1)
        #expect(running.terminal.output.contains("a session is already running"))
        #expect(!busy.operations.contains("on"))

        let refused = DrillClient(
            statuses: [snapshot(active: false)], log: [],
            onError: IPCError(
                code: .belowFloor, message: "Battery is at 18%, at or below the 20% floor.",
                hint: "Plug in, or: roost on --floor 15"))
        let below = drill(["drill"], client: refused, inputs: ["Kellys-MacBook-Pro"])
        #expect(below.result.exitCode == 1)
        #expect(below.terminal.output.contains("✗ battery is at 18%"))
    }

    @Test func pmsetLogParsesTimestampsKindsAndMessages() throws {
        let events = PmsetLog.parse(pmset)
        #expect(events.map(\.kind) == ["Assertions", "Sleep", "Wake"])
        #expect(events[1].date == ISO8601DateFormatter().date(from: "2026-11-29T19:03:09Z"))
        #expect(events[1].message.hasPrefix("Entering Sleep state due to 'Software Sleep"))
        #expect(PmsetLog.reason(events[1].message) == "Software Sleep")
        #expect(
            PmsetLog.reason("Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active")
                == "Clamshell Sleep")
    }

    @Test func drillLogPathHonorsXDGAndKeepsTheNewestValidLine() throws {
        #expect(
            DrillLog.path(environment: [:], homeDirectory: "/Users/bbugyi")
                == "/Users/bbugyi/.local/state/roost/drills.jsonl")
        #expect(
            DrillLog.path(environment: ["XDG_STATE_HOME": "/x/state"], homeDirectory: "/h")
                == "/x/state/roost/drills.jsonl")
        let path = temporaryPath()
        let first = DoctorTests().attestation(passed: true, osVersion: "26.4")
        let second = DoctorTests().attestation(passed: false, osVersion: "26.5")
        try DrillLog.append(first, to: path)
        try DrillLog.append(second, to: path)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{truncated\n".utf8))
        try handle.close()
        #expect(DrillLog.latest(at: path) == second)
        #expect(DrillLog.latest(at: path + ".missing") == nil)
    }

    // MARK: Fixtures

    private func snapshot(active: Bool, lid: String = "open") -> StateSnapshot {
        StateSnapshot(
            daemon: DaemonInfo(version: RoostCLI.version), active: active,
            session: active
                ? SessionSnapshot(
                    id: "drill-1", startedAt: "2026-11-29T19:00:05Z",
                    endsAt: "2026-11-29T19:03:05Z", remainingSeconds: 180, floorPercent: 20,
                    origin: "cli", maxEndsAt: "2026-11-30T03:00:05Z") : nil,
            battery: BatterySnapshot(percent: 71), lid: lid, thermal: "nominal")
    }

    private func logRow(sleep: String, woke: String?) -> SessionLogEntry {
        SessionLogEntry(
            startedAt: "2026-11-29T19:00:05Z", endedAt: "2026-11-29T19:03:06Z",
            reason: "Time is up.", slept: sleep == "confirmed", id: "drill-1", origin: "cli",
            reasonCode: "deadline", sleep: sleep, wokeAt: woke)
    }

    private struct Run {
        var result: CLIResult
        var terminal: ScriptedTerminal
        var host: FakeDrillHost
    }

    private func drill(
        _ arguments: [String], client: DrillClient, inputs: [String],
        stdinTTY: Bool = true, environment: [String: String] = [:],
        facts: DoctorFacts? = nil, pmset: String? = nil
    ) -> Run {
        let terminal = ScriptedTerminal(inputs: inputs)
        let host = FakeDrillHost(
            start: now, pmset: pmset ?? self.pmset, path: temporaryPath())
        let gathered = facts ?? DoctorTests().green()
        let result = RoostCLI.execute(
            CLIInvocation(
                arguments: arguments + ["--color", "never"], environment: environment, now: now,
                locale: locale, timeZone: timeZone, stdoutIsTTY: true, stdinIsTTY: stdinTTY,
                terminalWidth: 80, client: client, config: Config(),
                configPath: "/tmp/roost-test.toml", configExists: false,
                doctorFacts: FixedFacts(facts: gathered), drillTerminal: terminal,
                drillHost: host))
        return Run(result: result, terminal: terminal, host: host)
    }

    private func temporaryPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("roost-drill-\(UUID().uuidString)/drills.jsonl").path
    }

    private func assertGolden(
        _ name: String, _ actual: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Goldens").appendingPathComponent("\(name).txt")
        if ProcessInfo.processInfo.environment["ROOST_UPDATE_GOLDENS"] == "1" {
            try actual.write(to: url, atomically: true, encoding: .utf8)
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record(
                "missing golden \(name); rerun with ROOST_UPDATE_GOLDENS=1",
                sourceLocation: sourceLocation)
            return
        }
        let expected = try String(contentsOf: url, encoding: .utf8)
        #expect(actual == expected, "golden \(name)", sourceLocation: sourceLocation)
    }
}

final class ScriptedTerminal: DrillTerminal, @unchecked Sendable {
    private let lock = NSLock()
    private var inputs: [String]
    private var text = ""

    init(inputs: [String]) { self.inputs = inputs }

    var output: String {
        lock.lock()
        defer { lock.unlock() }
        return text
    }

    func write(_ value: String) {
        lock.lock()
        text += value
        lock.unlock()
    }

    func readLine() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !inputs.isEmpty else { return nil }
        let line = inputs.removeFirst()
        text += line + "\n"
        return line
    }
}

final class FakeDrillHost: DrillHost, @unchecked Sendable {
    private let lock = NSLock()
    private var clock: Date
    let pmset: String
    let path: String

    init(start: Date, pmset: String, path: String) {
        self.clock = start
        self.pmset = pmset
        self.path = path
    }

    var hostName: String { "Kellys-MacBook-Pro" }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return clock
    }

    func sleep(_ seconds: TimeInterval) {
        lock.lock()
        clock = clock.addingTimeInterval(seconds)
        lock.unlock()
    }

    func pmsetLog() -> String? { pmset.isEmpty ? nil : pmset }

    func attestationPath(environment: [String: String]) -> String { path }
}

/// Plays back status snapshots (the last one repeats) and log rows (the last
/// one repeats) and records every request.
final class DrillClient: DaemonClient, @unchecked Sendable {
    private let lock = NSLock()
    let statuses: [StateSnapshot]
    private let log: [SessionLogEntry]
    private let onError: IPCError?
    private var statusIndex = 0
    private var logIndex = 0
    private var sent: [Request] = []

    init(statuses: [StateSnapshot], log: [SessionLogEntry], onError: IPCError? = nil) {
        self.statuses = statuses
        self.log = log
        self.onError = onError
    }

    var requests: [Request] {
        lock.lock()
        defer { lock.unlock() }
        return sent
    }

    var operations: [String] { requests.map(\.operation.rawValue) }

    func send(_ request: Request) throws -> Response {
        lock.lock()
        defer { lock.unlock() }
        sent.append(request)
        switch request.operation {
        case .on:
            if let onError {
                return Response(id: request.id, state: statuses[0], error: onError)
            }
            let armed = statuses.first { $0.active } ?? statuses[0]
            return Response(id: request.id, state: armed)
        case .log:
            let rows = log.isEmpty ? [] : [log[min(logIndex, log.count - 1)]]
            logIndex += 1
            return Response(id: request.id, state: statuses.last!, log: rows)
        default:
            let state = statuses[min(statusIndex, statuses.count - 1)]
            statusIndex += 1
            return Response(id: request.id, state: state)
        }
    }

    func subscribe(_ request: Request) throws -> [Response] { [try send(request)] }

    func stream(_ request: Request, onResponse: @escaping @Sendable (Response) -> Bool) throws {
        _ = onResponse(try send(request))
    }
}
