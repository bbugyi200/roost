import Foundation
import RoostCore
import RoostIPC
import Testing

@testable import RoostCLI

struct InstallTests {
    private let locale = Locale(identifier: "en_US")
    private let timeZone = TimeZone(identifier: "America/New_York")!
    private let roostV1 = Data("roost-bin-v1\n".utf8)
    private let roostdV1 = Data("roostd-bin-v1\n".utf8)
    private let roostdV2 = Data("roostd-bin-v2\n".utf8)

    @Test func plistBytesAreStableAndContainJobSettings() throws {
        let layout = MachineLayout.production
        let roostd = LaunchdPlist.roostd(layout: layout)
        let failsafe = LaunchdPlist.failsafe(layout: layout)
        try assertGolden("plist-roostd", roostd)
        try assertGolden("plist-failsafe", failsafe)
        #expect(roostd == LaunchdPlist.roostd(layout: layout))
        #expect(failsafe == LaunchdPlist.failsafe(layout: layout))
        #expect(roostd.contains("<string>com.bbugyi.roostd</string>"))
        #expect(roostd.contains("<string>run</string>"))
        #expect(roostd.contains("<key>KeepAlive</key>"))
        #expect(roostd.contains("<key>RunAtLoad</key>"))
        #expect(failsafe.contains("<string>com.bbugyi.roost-failsafe</string>"))
        #expect(failsafe.contains("<string>failsafe</string>"))
        #expect(failsafe.contains("<key>StartInterval</key>"))
        #expect(failsafe.contains("<integer>60</integer>"))
        #expect(!failsafe.contains("KeepAlive"))
    }

    @Test func freshInstallPlanIsGolden() throws {
        let env = makeEnv()
        let text = run(
            ["install", "--dry-run", "--color", "never"], env: env)
        #expect(text.exitCode == 0)
        try assertGolden("install-fresh", text.stdout)
        let json = run(["install", "--dry-run", "-j"], env: env)
        #expect(json.exitCode == 0)
        try assertGolden("install-fresh-json", json.stdout)
        let object = try jsonObject(json.stdout)
        #expect(object["schema_version"] as? Int == 1)
        #expect(object["converged"] as? Bool == false)
        #expect(object["owner_uid"] as? Int == 501)
        #expect((object["sudo_argv"] as? [String])?.contains("--expect-plan") == true)
        #expect((object["sudo_argv"] as? [String])?.contains("--yes") == true)
        #expect((object["sudo_argv"] as? [String])?.contains("--from") == true)
        #expect((object["sudo_argv"] as? [String])?.contains("--owner") == true)
        #expect((object["plan_hash"] as? String)?.count == 64)
    }

    @Test func alreadyConvergedPrintsOkAndExitsZero() throws {
        let env = makeEnv()
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        let result = run(["install", "--dry-run", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        try assertGolden("install-converged", result.stdout)
        let json = try jsonObject(run(["install", "--dry-run", "-j"], env: env).stdout)
        #expect(json["converged"] as? Bool == true)
        #expect((json["changes"] as? [Any])?.isEmpty == true)
    }

    @Test func binaryUpgradeBootsOutBothJobsThenRewritesDaemon() throws {
        let env = makeEnv()
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        env.payload.roostd = roostdV2
        let result = run(["install", "--dry-run", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        try assertGolden("install-binary-upgrade", result.stdout)
        #expect(result.stdout.contains("bootout"))
        #expect(result.stdout.contains("com.bbugyi.roostd"))
        #expect(result.stdout.contains("com.bbugyi.roost-failsafe"))
        #expect(result.stdout.contains("/usr/local/libexec/roost/roostd"))
        #expect(result.stdout.contains("kickstart"))
    }

    @Test func policyChangeRewritesPolicyWithoutTouchingJobs() throws {
        var env = makeEnv(config: Config(maxDuration: "8h", minFloor: 10))
        seedDesired(env, roostd: roostdV1, config: Config(maxDuration: "8h", minFloor: 10))
        loadBoth(env)
        env.config = Config(maxDuration: "12h", minFloor: 10)
        let result = run(["install", "--dry-run", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        try assertGolden("install-policy-change", result.stdout)
        #expect(result.stdout.contains("policy.json"))
        #expect(result.stdout.contains("12h"))
        #expect(!result.stdout.contains("bootout"))
        #expect(!result.stdout.contains("kickstart"))
    }

    @Test func ownerChangeRewritesPolicyOwnerUID() throws {
        let env = makeEnv()
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        env.host.users["502"] = 502
        env.host.homes[502] = "/Users/other"
        let result = run(
            ["install", "--dry-run", "--owner", "502", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        try assertGolden("install-owner-change", result.stdout)
        #expect(result.stdout.contains("501"))
        #expect(result.stdout.contains("502"))
    }

    @Test func installRefusesWhileSessionIsActive() {
        let env = makeEnv()
        env.session.snapshot = StateSnapshot(
            active: true,
            session: SessionSnapshot(
                id: "s1", endsAt: "2026-11-27T21:32:00Z", remainingSeconds: 60, floorPercent: 20,
                origin: "cli", maxEndsAt: "2026-11-28T02:50:00Z"))
        let result = run(["install", "--dry-run", "--color", "never"], env: env)
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("session is active"))
        #expect(result.stdout.contains("roost off"))
    }

    @Test func hashMismatchPrintsBothHashes() {
        let env = makeEnv()
        let result = run(
            ["install", "--dry-run", "--expect-plan", "deadbeef", "--color", "never"], env: env)
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("deadbeef"))
        #expect(result.stdout.contains("roost install --dry-run"))
        let actual = run(["install", "--dry-run", "-j"], env: env)
        let hash = (try? jsonObject(actual.stdout)["plan_hash"] as? String) ?? ""
        #expect(result.stdout.contains(hash))
    }

    @Test func rootWithoutOwnerRefuses() {
        let env = makeEnv()
        env.host.euid = 0
        env.host.uid = 0
        env.host.sudoUID = nil
        let result = run(["install", "--dry-run", "--color", "never"], env: env)
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("No install owner"))
        #expect(result.stdout.contains("--owner"))
    }

    @Test func rootWithoutYesOnNonTTYRefusesToApply() {
        let env = makeEnv()
        env.host.euid = 0
        env.host.sudoUID = 501
        env.host.stdinIsTTY = false
        let result = run(["install", "--color", "never"], env: env)
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("without confirmation"))
    }

    @Test func installFailsWhenFromBinariesAreMissing() {
        let env = makeEnv()
        env.payload.loadError = .missingBinaries("/from")
        let result = run(["install", "--dry-run", "--color", "never"], env: env)
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("must contain both roost and roostd"))
    }

    @Test func uninstallSucceedsWhenFromBinariesAreMissing() {
        // Production /usr/local/bin holds roost but not roostd; uninstall only
        // removes, so it must not require --from payloads.
        let env = makeEnv()
        env.payload.loadError = .missingBinaries("/from")
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        let result = run(["uninstall", "--dry-run", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("bootout"))
    }

    @Test func applyFreshInstallWritesFilesAndStartsJobs() throws {
        let env = makeEnv()
        env.host.euid = 0
        env.host.sudoUID = 501
        env.session.snapshot = StateSnapshot(
            daemon: DaemonInfo(version: RoostCLI.version, reachable: true))
        let result = run(["install", "--yes", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        #expect(env.fileSystem.observe("/usr/local/bin/roost").exists)
        #expect(env.fileSystem.observe("/usr/local/libexec/roost/roostd").exists)
        #expect(env.fileSystem.observe("/Library/LaunchDaemons/com.bbugyi.roostd.plist").exists)
        #expect(
            env.fileSystem.observe("/Library/LaunchDaemons/com.bbugyi.roost-failsafe.plist").exists)
        #expect(env.fileSystem.observe("/Library/Application Support/Roost/policy.json").exists)
        #expect(env.launchctl.loaded.contains(MachineLayout.roostdLabel))
        #expect(env.launchctl.loaded.contains(MachineLayout.failsafeLabel))
        #expect(env.launchctl.log.contains("bootstrap \(MachineLayout.roostdLabel)"))
        #expect(env.launchctl.log.contains("kickstart \(MachineLayout.failsafeLabel)"))
        let policy = try JSONDecoder().decode(
            PolicyFile.self,
            from: env.fileSystem.observe("/Library/Application Support/Roost/policy.json")
                .contents ?? Data())
        #expect(policy.ownerUID == 501)
        #expect(Int(policy.maxDurationSeconds) == 8 * 3600)
    }

    @Test func uninstallWithActiveSessionEndsThenRemoves() {
        let env = makeEnv()
        env.host.euid = 0
        env.host.sudoUID = 501
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        env.session.snapshot = StateSnapshot(
            daemon: DaemonInfo(version: RoostCLI.version, reachable: true), active: true)
        env.session.record = true
        env.session.endResult = .verifiedOff
        let result = run(["uninstall", "--yes", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        #expect(env.session.endCalls == 1)
        #expect(!env.fileSystem.observe("/usr/local/bin/roost").exists)
        #expect(!env.launchctl.loaded.contains(MachineLayout.roostdLabel))
        #expect(!env.launchctl.loaded.contains(MachineLayout.failsafeLabel))
    }

    @Test func uninstallDeadSocketRunsFailsafe() {
        let env = makeEnv()
        env.host.euid = 0
        env.host.sudoUID = 501
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        env.session.snapshot = nil
        env.session.record = true
        env.session.endResult = .failsafeVerifiedOff
        let result = run(["uninstall", "--yes", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        #expect(env.session.endCalls == 1)
        #expect(!env.fileSystem.observe("/usr/local/libexec/roost/roostd").exists)
    }

    @Test func uninstallFailedClearStopsBeforeTouchingFailsafe() {
        let env = makeEnv()
        env.host.euid = 0
        env.host.sudoUID = 501
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        env.session.snapshot = StateSnapshot(
            daemon: DaemonInfo(version: RoostCLI.version, reachable: true),
            active: true,
            problem: ProblemSnapshot(
                code: "clear_failed", message: "clear failed", hint: "inspect"))
        env.session.record = true
        env.session.endResult = .failedClear
        let result = run(["uninstall", "--yes", "--color", "never"], env: env)
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("could not be cleared"))
        #expect(result.stdout.contains("sudo pmset -a disablesleep 0"))
        #expect(env.launchctl.loaded.contains(MachineLayout.failsafeLabel))
        #expect(env.launchctl.loaded.contains(MachineLayout.roostdLabel))
        #expect(env.fileSystem.observe("/usr/local/libexec/roost/roostd").exists)
        #expect(!env.launchctl.log.contains("bootout \(MachineLayout.failsafeLabel)"))
    }

    @Test func uninstallForeignFlagIsReportedAndLeftAlone() {
        let env = makeEnv()
        env.host.euid = 0
        env.host.sudoUID = 501
        seedDesired(env, roostd: roostdV1)
        loadBoth(env)
        env.session.snapshot = StateSnapshot(
            daemon: DaemonInfo(version: RoostCLI.version, reachable: true),
            problem: ProblemSnapshot(
                code: "foreign_flag", message: "foreign", hint: "inspect"))
        env.session.endResult = .foreignFlag
        let result = run(["uninstall", "--yes", "--color", "never"], env: env)
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("left unchanged"))
        #expect(!env.fileSystem.observe("/usr/local/bin/roost").exists)
        #expect(!env.launchctl.loaded.contains(MachineLayout.roostdLabel))
    }

    @Test func nonRootApplyPrintsSudoArgvAndExitsOne() throws {
        let env = makeEnv()
        env.host.euid = 501
        let result = run(["install", "--color", "never"], env: env)
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("sudo /from/roost install --yes --expect-plan"))
        #expect(result.stdout.contains("--from /from --owner 501"))
        #expect(!env.fileSystem.observe("/usr/local/bin/roost").exists)
    }

    @Test func policyComesFromOwnerHomeNotProcessHome() throws {
        let env = makeEnv()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "roost-owner-\(UUID().uuidString)")
        let configDir = home.appendingPathComponent(".config/roost")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try """
        max_duration = "6h"
        min_floor = 15
        """.write(
            to: configDir.appendingPathComponent("config.toml"), atomically: true,
            encoding: .utf8)
        env.host.homes[501] = home.path
        let result = RoostCLI.execute(
            CLIInvocation(
                arguments: ["install", "--dry-run", "-j"],
                environment: [:],
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: false,
                client: MissingDaemon(),
                installEnvironment: env.environment
            ))
        #expect(result.exitCode == 0)
        let policy = try jsonObject(result.stdout)["policy"] as? [String: Any]
        #expect(policy?["max_duration_s"] as? Int == 6 * 3600)
        #expect(policy?["min_floor_pct"] as? Int == 15)
    }

    @Test func jsonContractIncludesPolicyAndChanges() throws {
        let env = makeEnv()
        let object = try jsonObject(run(["install", "--dry-run", "-j"], env: env).stdout)
        let policy = object["policy"] as? [String: Any]
        #expect(policy?["max_duration_s"] as? Int == 8 * 3600)
        #expect(policy?["min_floor_pct"] as? Int == 10)
        #expect(policy?["owner_uid"] as? Int == 501)
        let changes = try #require(object["changes"] as? [[String: Any]])
        #expect(changes.contains { ($0["action"] as? String) == "write" })
        #expect(changes.contains { ($0["action"] as? String) == "bootstrap" })
        #expect(changes.contains { ($0["action"] as? String) == "kickstart" })
    }

    private func run(
        _ arguments: [String], env: TestInstallEnv, config: Config? = nil
    ) -> CLIResult {
        RoostCLI.execute(
            CLIInvocation(
                arguments: arguments,
                environment: [:],
                locale: locale,
                timeZone: timeZone,
                stdoutIsTTY: false,
                stdinIsTTY: env.host.stdinIsTTY,
                terminalWidth: 80,
                client: MissingDaemon(),
                config: config ?? env.config,
                configPath: "/tmp/roost-test.toml",
                configExists: true,
                installEnvironment: env.environment
            ))
    }

    private func makeEnv(config: Config = Config()) -> TestInstallEnv {
        let files = FakeInstallFileSystem()
        let launchctl = FakeLaunchctl()
        let host = FakeInstallHost()
        let session = FakeSessionProbe()
        let payload = FakeInstallPayload(roost: roostV1, roostd: roostdV1)
        let environment = InstallEnvironment(
            layout: .production,
            fileSystem: files,
            launchctl: launchctl,
            session: session,
            host: host,
            payload: payload
        )
        return TestInstallEnv(
            fileSystem: files, launchctl: launchctl, host: host, session: session,
            payload: payload, config: config, environment: environment)
    }

    private func seedDesired(
        _ env: TestInstallEnv, roostd: Data, config: Config = Config()
    ) {
        let policy = PolicyFile(policy: config.policy, ownerUID: 501)
        let binaries = InstallBinaries(roost: roostV1, roostd: roostd)
        let files = try! InstallPlanner.desiredFiles(
            layout: .production, binaries: binaries, policy: policy)
        for file in files {
            try! env.fileSystem.write(
                file.path, data: file.contents, mode: file.mode, uid: file.uid, gid: file.gid)
        }
    }

    private func loadBoth(_ env: TestInstallEnv) {
        env.launchctl.loaded = [MachineLayout.roostdLabel, MachineLayout.failsafeLabel]
    }

    private func jsonObject(_ text: String) throws -> [String: Any] {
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

private struct TestInstallEnv {
    var fileSystem: FakeInstallFileSystem
    var launchctl: FakeLaunchctl
    var host: FakeInstallHost
    var session: FakeSessionProbe
    var payload: FakeInstallPayload
    var config: Config
    var environment: InstallEnvironment
}

private final class FakeInstallFileSystem: InstallFileSystem, @unchecked Sendable {
    struct Entry {
        var data: Data
        var mode: UInt16
        var uid: UInt32
        var gid: UInt32
        var isDirectory: Bool
    }

    var files: [String: Entry] = [:]

    func observe(_ path: String) -> ObservedFile {
        guard let entry = files[path] else { return .missing(path) }
        if entry.isDirectory {
            return ObservedFile(
                path: path, exists: true, mode: entry.mode, uid: entry.uid, gid: entry.gid,
                isDirectory: true)
        }
        return ObservedFile(
            path: path, exists: true, sha256: SHA256.hash(entry.data), mode: entry.mode,
            uid: entry.uid, gid: entry.gid, contents: entry.data)
    }

    func write(_ path: String, data: Data, mode: UInt16, uid: UInt32, gid: UInt32) throws {
        try ensureDirectory(
            URL(fileURLWithPath: path).deletingLastPathComponent().path,
            mode: MachineLayout.directoryMode, uid: uid, gid: gid)
        files[path] = Entry(data: data, mode: mode, uid: uid, gid: gid, isDirectory: false)
    }

    func remove(_ path: String) throws {
        files[path] = nil
        let prefix = path.hasSuffix("/") ? path : path + "/"
        for key in files.keys where key.hasPrefix(prefix) { files[key] = nil }
    }

    func ensureDirectory(_ path: String, mode: UInt16, uid: UInt32, gid: UInt32) throws {
        if files[path] == nil {
            files[path] = Entry(
                data: Data(), mode: mode, uid: uid, gid: gid, isDirectory: true)
        }
    }
}

private final class FakeLaunchctl: InstallLaunchctl, @unchecked Sendable {
    var loaded: Set<String> = []
    var log: [String] = []

    func isLoaded(_ label: String) -> Bool { loaded.contains(label) }

    func bootout(_ label: String) throws {
        loaded.remove(label)
        log.append("bootout \(label)")
    }

    func bootstrap(label: String, plist: String) throws {
        _ = plist
        loaded.insert(label)
        log.append("bootstrap \(label)")
    }

    func kickstart(_ label: String) throws {
        log.append("kickstart \(label)")
    }

    func printJob(_ label: String) throws {
        if !loaded.contains(label) {
            throw InstallFailure.io("not loaded \(label)")
        }
    }
}

private final class FakeInstallHost: InstallHost, @unchecked Sendable {
    var euid: UInt32 = 501
    var uid: UInt32 = 501
    var sudoUID: UInt32?
    var stdinIsTTY = false
    var executablePath = "/from/roost"
    var executableDirectory = "/from"
    var homes: [UInt32: String] = [501: "/Users/bbugyi"]
    var users: [String: UInt32] = ["bbugyi": 501]
    var confirmResult = true

    func homeDirectory(forUID uid: UInt32) -> String? { homes[uid] }

    func resolveUser(_ spec: String) -> UInt32? {
        if let mapped = users[spec] { return mapped }
        return UInt32(spec)
    }

    func confirm(_ prompt: String) -> Bool {
        _ = prompt
        return confirmResult
    }
}

private final class FakeSessionProbe: InstallSessionProbe, @unchecked Sendable {
    var snapshot: StateSnapshot?
    var record = false
    var endResult: UninstallEndResult = .notNeeded
    var endCalls = 0

    func currentSnapshot() -> StateSnapshot? { snapshot }
    func recordExists() -> Bool { record }

    func endForUninstall() -> UninstallEndResult {
        endCalls += 1
        if endResult == .verifiedOff || endResult == .failsafeVerifiedOff {
            snapshot = StateSnapshot(
                daemon: DaemonInfo(version: RoostCLI.version, reachable: true), active: false)
            record = false
        }
        return endResult
    }

    func waitUntilReachable(timeout: TimeInterval) -> StateSnapshot? {
        _ = timeout
        return snapshot
            ?? StateSnapshot(daemon: DaemonInfo(version: RoostCLI.version, reachable: true))
    }
}

private final class FakeInstallPayload: InstallPayload, @unchecked Sendable {
    var roost: Data
    var roostd: Data
    var loadError: InstallFailure?

    init(roost: Data, roostd: Data) {
        self.roost = roost
        self.roostd = roostd
    }

    func load(from directory: String) throws -> InstallBinaries {
        if let loadError { throw loadError }
        _ = directory
        return InstallBinaries(roost: roost, roostd: roostd)
    }
}

private struct MissingDaemon: DaemonClient {
    func send(_ request: Request) throws -> Response {
        _ = request
        throw CLIClientError.notRunning
    }

    func subscribe(_ request: Request) throws -> [Response] {
        _ = request
        throw CLIClientError.notRunning
    }

    func stream(
        _ request: Request, onResponse: @escaping @Sendable (Response) -> Bool
    ) throws {
        _ = request
        _ = onResponse
        throw CLIClientError.notRunning
    }
}
