import Foundation
import RoostCore
import RoostIPC
import RoostTestSupport
import Testing

@testable import RoostCLI

struct RoostCLITests {
    private let locale = Locale(identifier: "en_US")
    private let timeZone = TimeZone(identifier: "America/New_York")!
    private let now = ISO8601DateFormatter().date(from: "2026-11-27T20:02:00Z")!

    @Test func defaultCommandIsStatus() {
        let daemon = FakeDaemon(scenario: .off)
        let implicit = run(["--color", "never"], daemon: daemon)
        let explicit = run(["status", "--color", "never"], daemon: daemon)
        #expect(implicit.exitCode == 0)
        #expect(implicit.stdout == explicit.stdout)
        #expect(implicit.stdout.contains("roost is off"))
    }

    @Test func statusGoldensMatchFakeDaemonScenarios() throws {
        let scenarios: [(String, FakeDaemonScenario)] = [
            ("off", .off),
            ("on", .on),
            ("ending-soon", .endingSoon),
            ("problem", .problem),
            ("problem-state", .problemState),
            ("not-installed", .notInstalled),
            ("below-floor", .refusal(.belowFloor)),
        ]
        for (name, scenario) in scenarios {
            let daemon = FakeDaemon(scenario: scenario)
            for width in [60, 80, 120] {
                let result = run(
                    ["status", "--color", "always"], daemon: daemon, width: width, tty: true)
                try assertGolden("status-\(name)-w\(width)", result.stdout)
            }
            try assertGolden(
                "status-\(name)-w80-nocolor",
                run(["status", "--color", "never"], daemon: daemon).stdout)
            try assertGolden(
                "status-\(name)-w80-ascii",
                run(["status", "--ascii", "--color", "never"], daemon: daemon).stdout)
        }
    }

    @Test func commandScreensMatchMockups() throws {
        try assertGolden(
            "on-success-w80",
            run(
                ["on", "90m", "--floor", "30", "--color", "never"],
                daemon: FakeDaemon(scenario: .off, now: now)
            )
            .stdout)
        try assertGolden(
            "on-refusal-w80",
            run(
                ["on", "--color", "never"],
                daemon: FakeDaemon(scenario: .refusal(.belowFloor))
            ).stdout)
        try assertGolden(
            "off-closed-w80",
            run(["off", "--color", "never"], daemon: FakeDaemon(scenario: .on)).stdout)
        try assertGolden(
            "log-w80",
            run(["log", "--color", "never"], daemon: FakeDaemon(scenario: .off)).stdout)
        try assertGolden(
            "config-show",
            run(["config", "show", "--color", "never"]).stdout)
        try assertGolden(
            "not-running",
            run(["status", "--color", "never"], missing: true).stdout)
    }

    @Test func jsonContractIncludesSchemaAndReachability() throws {
        let on = run(["status", "-j"], daemon: FakeDaemon(scenario: .on))
        #expect(on.exitCode == 0)
        let object = try json(on.stdout)
        #expect(object["schema_version"] as? Int == 1)
        #expect(object["active"] as? Bool == true)
        #expect((object["daemon"] as? [String: Any])?["reachable"] as? Bool == true)
        #expect((object["session"] as? [String: Any])?["remaining_seconds"] as? Double == 6120)

        let missing = run(["status", "-j"], missing: true)
        #expect(missing.exitCode == 1)
        let unreachable = try json(missing.stdout)
        #expect(unreachable["schema_version"] as? Int == 1)
        #expect((unreachable["daemon"] as? [String: Any])?["reachable"] as? Bool == false)

        let refusal = run(["on", "-j"], daemon: FakeDaemon(scenario: .refusal(.belowFloor)))
        #expect(refusal.exitCode == 1)
        let refused = try json(refusal.stdout)
        #expect((refused["battery"] as? [String: Any])?["pct"] as? Int == 18)
    }

    @Test func exitCodesCoverSuccessRefusalUsageAndMissingDaemon() {
        #expect(run(["status"], daemon: FakeDaemon(scenario: .on)).exitCode == 0)
        #expect(run(["on"], daemon: FakeDaemon(scenario: .refusal(.belowFloor))).exitCode == 1)
        #expect(run(["status"], missing: true).exitCode == 1)
        #expect(run(["on", "nope"]).exitCode == 2)
        #expect(run(["not-a-command"]).exitCode == 2)
        #expect(run(["version"]).exitCode == 0)
        // Bare install/uninstall exit codes depend on the ambient machine
        // (real filesystem, real euid: containers run as root, macOS does
        // not), so they are covered deterministically in InstallTests instead.
        #expect(run(["install", "--help"]).exitCode == 0)
        #expect(run(["uninstall", "--help"]).exitCode == 0)
    }

    @Test func originUsesSSHConnection() {
        let daemon = FakeDaemon(scenario: .off, now: now)
        let result = run(
            ["on", "90m", "--color", "never"],
            daemon: daemon,
            environment: ["SSH_CONNECTION": "10.8.0.2 43210 10.8.0.1 22"]
        )
        #expect(result.exitCode == 0)
        let status = daemon.handle(Request(operation: .status))[0]
        #expect(status.state.session?.origin == "ssh{10.8.0.2}")
    }

    @Test func watchPipedPrintsCompactLines() {
        let result = run(
            ["status", "--watch", "--color", "never"],
            daemon: FakeDaemon(scenario: .on),
            tty: false
        )
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("on "))
        #expect(result.stdout.contains("lid closed"))
        #expect(!result.stdout.contains("████"))
    }

    @Test func watchDeduplicatesIdenticalStates() {
        let repeated = watch(
            ["status", "--watch", "--color", "never"],
            script: [Response(id: "a", state: onState), Response(id: "b", state: onState)]
        )
        #expect(repeated.exitCode == 0)
        #expect(repeated.stdout.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 1)
        let changed = watch(
            ["status", "--watch", "--color", "never"],
            script: [Response(id: "a", state: onState), Response(id: "b", state: offState)]
        )
        #expect(changed.exitCode == 0)
        #expect(changed.stdout.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 2)
    }

    @Test func watchExitsOneWhenTheStreamTimesOut() {
        let result = RoostCLI.execute(
            CLIInvocation(
                arguments: ["status", "--watch", "--color", "never"],
                environment: [:],
                now: now,
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: false,
                terminalWidth: 80,
                client: TimeoutClient(),
                config: Config(),
                configPath: "/tmp/roost-test.toml",
                configExists: false
            ))
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("timed out"))
    }

    @Test func watchSinkEmitsPipedFramesBeforeTheNextResponse() {
        let box = SinkBox()
        let client = StreamingScriptClient(script: [
            Response(id: "a", state: onState), Response(id: "b", state: offState),
        ]) { _ in
            box.snapshot()
        }
        let result = watch(
            ["status", "--watch", "--color", "never"],
            client: client,
            sink: box.append
        )
        #expect(result.exitCode == 0)
        #expect(result.stdout.isEmpty)
        let beforeSecond = box.snapshots.first ?? ""
        #expect(beforeSecond.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 1)
        #expect(box.text.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 2)
    }

    @Test func watchSinkClearsTheTTYBetweenFrames() {
        let box = SinkBox()
        let client = StreamingScriptClient(script: [
            Response(id: "a", state: onState), Response(id: "b", state: offState),
        ]) { _ in
            box.snapshot()
        }
        let result = watch(
            ["status", "--watch", "--color", "never"],
            client: client,
            tty: true,
            sink: box.append
        )
        #expect(result.exitCode == 0)
        #expect(result.stdout.isEmpty)
        let chunks = box.chunks
        #expect(chunks.count == 2)
        #expect(chunks[1].hasPrefix("\u{001B}[H\u{001B}[J"))
    }

    @Test func watchSinkKeepsTheFirstFrameWhenTheStreamTimesOut() {
        let box = SinkBox()
        let result = RoostCLI.execute(
            CLIInvocation(
                arguments: ["status", "--watch", "--color", "never"],
                environment: [:],
                now: now,
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: false,
                terminalWidth: 80,
                client: TimeoutAfterOneClient(frame: Response(id: "a", state: onState)),
                config: Config(),
                configPath: "/tmp/roost-test.toml",
                configExists: false,
                stdoutSink: box.append
            ))
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("timed out"))
        #expect(box.text.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 1)
    }

    @Test func versionAndCompletionAndConfigPath() {
        #expect(run(["version"]).stdout == "roost 0.1.0\n")
        let completion = run(["completion", "zsh"])
        #expect(completion.exitCode == 0)
        #expect(completion.stdout.contains("roost"))
        let path = run(["config", "path"])
        #expect(path.exitCode == 0)
        #expect(path.stdout.contains("roost-test.toml"))
    }

    @Test func talksToFakeDaemonOverUnixSocket() throws {
        let path = "/tmp/roost-cli-\(UUID().uuidString).sock"
        let daemon = FakeDaemon(scenario: .on)
        try daemon.startSocket(at: path)
        defer { daemon.stopSocket() }
        let result = RoostCLI.execute(
            CLIInvocation(
                arguments: ["status", "--color", "never"],
                environment: ["ROOST_SOCKET": path],
                now: now,
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: false,
                terminalWidth: 80,
                client: nil,
                config: Config(),
                configPath: "/tmp/roost-test.toml",
                configExists: false
            ))
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("roost is on"))
        #expect(result.stdout.contains("athena (2), apollo"))
    }

    @Test func missingSocketIsInstallHint() throws {
        let path = "/tmp/roost-missing-\(UUID().uuidString).sock"
        let result = RoostCLI.execute(
            CLIInvocation(
                arguments: ["status", "--color", "never"],
                environment: ["ROOST_SOCKET": path],
                now: now,
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: false,
                terminalWidth: 80,
                client: nil,
                config: Config(),
                configPath: "/tmp/roost-test.toml",
                configExists: false
            ))
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("roost isn't running on this Mac"))
        #expect(result.stdout.contains("sudo roost install"))
    }

    private var onState: StateSnapshot {
        StateSnapshot(
            active: true,
            session: SessionSnapshot(
                id: "s1", endsAt: "2026-11-27T21:32:00Z", remainingSeconds: 6120,
                floorPercent: 20, origin: "cli", maxEndsAt: "2026-11-28T02:50:00Z"),
            battery: BatterySnapshot(percent: 61),
            lid: "closed",
            thermal: "nominal"
        )
    }

    private var offState: StateSnapshot {
        StateSnapshot(
            battery: BatterySnapshot(percent: 61), lid: "open", thermal: "nominal")
    }

    private func watch(_ arguments: [String], script: [Response]) -> CLIResult {
        watch(arguments, client: ScriptClient(script: script))
    }

    private func watch(
        _ arguments: [String],
        client: any DaemonClient,
        tty: Bool = false,
        sink: (@Sendable (String) -> Void)? = nil
    ) -> CLIResult {
        RoostCLI.execute(
            CLIInvocation(
                arguments: arguments,
                environment: [:],
                now: now,
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: tty,
                terminalWidth: 80,
                client: client,
                config: Config(),
                configPath: "/tmp/roost-test.toml",
                configExists: false,
                stdoutSink: sink
            ))
    }

    private func run(
        _ arguments: [String],
        daemon: FakeDaemon? = nil,
        missing: Bool = false,
        environment: [String: String] = [:],
        width: Int = 80,
        tty: Bool = false,
        config: Config = Config()
    ) -> CLIResult {
        let client: (any DaemonClient)?
        if missing {
            client = MissingDaemon()
        } else if let daemon {
            client = TestClient(daemon: daemon)
        } else {
            client = TestClient(daemon: FakeDaemon(scenario: .off))
        }
        return RoostCLI.execute(
            CLIInvocation(
                arguments: arguments,
                environment: environment,
                now: now,
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: tty,
                terminalWidth: width,
                client: client,
                config: config,
                configPath: "/tmp/roost-test.toml",
                configExists: false
            ))
    }

    private func json(_ text: String) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        guard let dictionary = object as? [String: Any] else {
            throw CLIClientError.transport("expected a JSON object")
        }
        return dictionary
    }

    private func assertGolden(
        _ name: String, _ actual: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Goldens")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name).txt")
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

private struct TestClient: DaemonClient {
    let daemon: FakeDaemon

    func send(_ request: Request) throws -> Response {
        guard let response = daemon.handle(request).first else {
            throw CLIClientError.emptyResponse
        }
        return response
    }

    func subscribe(_ request: Request) throws -> [Response] {
        daemon.handle(request)
    }

    func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        for response in daemon.handle(request) {
            if !onResponse(response) { break }
        }
    }
}

private struct ScriptClient: DaemonClient {
    let script: [Response]

    func send(_ request: Request) throws -> Response {
        guard let first = script.first else { throw CLIClientError.emptyResponse }
        _ = request
        return first
    }

    func subscribe(_ request: Request) throws -> [Response] {
        _ = request
        return script
    }

    func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        _ = request
        for response in script {
            if !onResponse(response) { break }
        }
    }
}

private final class SinkBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    private var storedSnapshots: [String] = []

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return stored.joined()
    }

    var chunks: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    var snapshots: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedSnapshots
    }

    func append(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(text)
    }

    func snapshot() {
        lock.lock()
        defer { lock.unlock() }
        storedSnapshots.append(stored.joined())
    }
}

private final class StreamingScriptClient: DaemonClient, @unchecked Sendable {
    let script: [Response]
    let beforeNext: @Sendable (Int) -> Void

    init(script: [Response], beforeNext: @escaping @Sendable (Int) -> Void) {
        self.script = script
        self.beforeNext = beforeNext
    }

    func send(_ request: Request) throws -> Response {
        guard let first = script.first else { throw CLIClientError.emptyResponse }
        _ = request
        return first
    }

    func subscribe(_ request: Request) throws -> [Response] {
        _ = request
        return script
    }

    func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        _ = request
        for (index, response) in script.enumerated() {
            if index > 0 { beforeNext(index) }
            if !onResponse(response) { break }
        }
    }
}

private struct TimeoutAfterOneClient: DaemonClient {
    let frame: Response

    func send(_ request: Request) throws -> Response {
        _ = request
        return frame
    }

    func subscribe(_ request: Request) throws -> [Response] {
        _ = request
        return [frame]
    }

    func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        _ = request
        _ = onResponse(frame)
        throw CLIClientError.transport("Unix socket stream timed out.")
    }
}

private struct TimeoutClient: DaemonClient {
    func send(_ request: Request) throws -> Response {
        _ = request
        throw CLIClientError.transport("Unix socket stream timed out.")
    }

    func subscribe(_ request: Request) throws -> [Response] {
        _ = request
        throw CLIClientError.transport("Unix socket stream timed out.")
    }

    func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        _ = request
        _ = onResponse
        throw CLIClientError.transport("Unix socket stream timed out.")
    }
}

private struct MissingDaemon: DaemonClient {
    func send(_ request: Request) throws -> Response { throw CLIClientError.notRunning }
    func subscribe(_ request: Request) throws -> [Response] { throw CLIClientError.notRunning }
    func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        _ = onResponse
        throw CLIClientError.notRunning
    }
}
