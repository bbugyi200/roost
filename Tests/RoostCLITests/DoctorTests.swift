import Foundation
import RoostCore
import RoostIPC
import RoostTestSupport
import Testing

@testable import RoostCLI

struct DoctorTests {
    private let locale = Locale(identifier: "en_US")
    private let timeZone = TimeZone(identifier: "America/New_York")!
    private let now = ISO8601DateFormatter().date(from: "2026-11-29T19:00:00Z")!

    // MARK: Doctor screen

    @Test func greenMacIsAllOkApartFromProof() throws {
        let result = doctor(["doctor", "--color", "never"], facts: green())
        #expect(result.exitCode == 0)
        #expect(!result.stdout.contains("✗"))
        #expect(result.stdout.contains("⚠ no drill on record"))
        try assertGolden("doctor-green-w80", result.stdout)
        try assertGolden(
            "doctor-green-w80-ascii",
            doctor(["doctor", "--ascii", "--color", "never"], facts: green()).stdout)
        try assertGolden(
            "doctor-green-w80-color",
            doctor(["doctor", "--color", "always"], facts: green()).stdout)
    }

    @Test func passedDrillMakesEverythingGreen() throws {
        var facts = green()
        facts.lastDrill = attestation(passed: true, osVersion: "26.5")
        let result = doctor(["doctor", "--color", "never"], facts: facts)
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("✓ all 14 checks pass"))
        #expect(result.stdout.contains("✓ the last drill passed · Sun Nov 29 on macOS 26.5"))
    }

    @Test func problemsExitOneAndEveryProblemHasAFix() throws {
        let result = doctor(["doctor", "--color", "never"], facts: broken())
        #expect(result.exitCode == 1)
        try assertGolden("doctor-problems-w80", result.stdout)
        let lines = result.stdout.split(separator: "\n").map(String.init)
        for (index, line) in lines.enumerated()
        where line.hasPrefix("   ✗") || line.hasPrefix("   ⚠") {
            #expect(
                index + 1 < lines.count && lines[index + 1].contains("→ "),
                "no fix after \(line)")
        }
    }

    @Test func warningsAloneExitZero() {
        var facts = green()
        facts.notifications = NotificationFacts(authorization: "authorized", alertStyle: "banner")
        let result = doctor(["doctor", "--color", "never"], facts: facts)
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("⚠ the alert style is Temporary"))
        #expect(
            result.stdout.contains(
                "→ System Settings › Notifications › Roost › Alert Style: Persistent"))
        #expect(result.stdout.contains("⚠ 2 warnings · 12 ok"))
    }

    @Test func jsonContractListsEveryCheck() throws {
        let result = doctor(["doctor", "-j"], facts: broken())
        #expect(result.exitCode == 1)
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        #expect(object["schema_version"] as? Int == 1)
        #expect(object["ok"] as? Bool == false)
        #expect(object["version"] as? String == RoostCLI.version)
        #expect(object["os_version"] as? String == "26.5")
        let counts = try #require(object["counts"] as? [String: Int])
        #expect(counts["fail"] ?? 0 > 0)
        let checks = try #require(object["checks"] as? [[String: Any]])
        let ids = checks.compactMap { $0["id"] as? String }
        for id in [
            "install.daemon", "install.socket", "install.heartbeat", "install.failsafe",
            "install.policy", "sleep.flag", "reach.remote_login", "reach.tailscale",
            "notify.app", "security.screen_lock", "proof.drill",
        ] {
            #expect(ids.contains(id), "missing \(id)")
        }
        for check in checks where (check["status"] as? String) != "ok" {
            #expect(check["fix"] is String, "no fix for \(check["id"] ?? "?")")
        }
        let green = doctor(["doctor", "--json"], facts: green())
        #expect(green.exitCode == 0)
    }

    @Test func flagOwnershipCases() {
        func flagCheck(_ flag: FlagState, active: Bool, problem: String? = nil) -> DoctorCheck? {
            var facts = green()
            facts.flag = flag
            facts.snapshot?.active = active
            if active {
                facts.snapshot?.session = SessionSnapshot(
                    id: "s", endsAt: "2026-11-29T20:30:00Z", remainingSeconds: 5400,
                    floorPercent: 20, origin: "cli", maxEndsAt: "2026-11-30T03:00:00Z")
            }
            if let problem {
                facts.snapshot?.problem = ProblemSnapshot(code: problem, message: "m", hint: "h")
            }
            return Doctor.report(facts, locale: locale, timeZone: timeZone).checks.first {
                $0.id == "sleep.flag"
            }
        }
        #expect(flagCheck(.off, active: false)?.status == .ok)
        let owned = flagCheck(.on, active: true)
        #expect(owned?.status == .ok)
        #expect(owned?.detail == "until 3:30 PM")
        let foreign = flagCheck(.on, active: false)
        #expect(foreign?.status == .fail)
        #expect(foreign?.fix == "sudo pmset -a disablesleep 0")
        #expect(flagCheck(.off, active: true)?.status == .warn)
        #expect(flagCheck(.unknown, active: false)?.status == .warn)
        #expect(flagCheck(.off, active: false, problem: "clear_failed")?.status == .fail)
    }

    @Test func failsafeAndHeartbeatAges() {
        func check(_ id: String, _ mutate: (inout DoctorFacts) -> Void) -> DoctorCheck? {
            var facts = green()
            mutate(&facts)
            return Doctor.report(facts, locale: locale, timeZone: timeZone).checks.first {
                $0.id == id
            }
        }
        #expect(check("install.failsafe") { _ in }?.status == .ok)
        #expect(
            check("install.failsafe") {
                $0.failsafeStamp = FailsafeStamp(
                    epoch: Int64(now.timeIntervalSince1970) - 600, action: "no_record",
                    exitCode: 0)
            }?.status == .fail)
        #expect(check("install.failsafe") { $0.failsafeStamp = nil }?.status == .warn)
        #expect(
            check("install.failsafe") {
                $0.failsafeStamp?.exitCode = 1
                $0.failsafeStamp?.action = "flag_unknown"
            }?.status == .warn)
        #expect(check("install.failsafe") { $0.failsafeJob = nil }?.status == .fail)
        #expect(
            check("install.heartbeat") {
                $0.heartbeat = HeartbeatFacts(wallEpoch: now.timeIntervalSince1970 - 45)
            }?.status == .warn)
        #expect(
            check("install.heartbeat") {
                $0.heartbeat = HeartbeatFacts(wallEpoch: now.timeIntervalSince1970 - 300)
            }?.status == .fail)
        let mismatch = check("install.socket") { $0.snapshot?.daemon.version = "0.0.9" }
        #expect(mismatch?.status == .fail)
        #expect(mismatch?.fix == "sudo roost install")
        #expect(
            check("install.policy") { $0.policy?.ownerUID = 777 }?.status == .warn)
    }

    @Test func proofStalesAfterAnOSUpdateAndFailsOnAFailedDrill() {
        var facts = green()
        facts.lastDrill = attestation(passed: true, osVersion: "26.4")
        let stale = Doctor.report(facts, locale: locale, timeZone: timeZone).checks.last
        #expect(stale?.status == .warn)
        #expect(stale?.detail == "macOS 26.4 on Sun Nov 29; now 26.5")
        facts.lastDrill = attestation(passed: false, osVersion: "26.5")
        let failed = Doctor.report(facts, locale: locale, timeZone: timeZone).checks.last
        #expect(failed?.status == .fail)
        #expect(failed?.detail?.contains("the lock screen appeared") == true)
    }

    // MARK: Parsers

    @Test func launchctlPrintParsesTopLevelFieldsOnly() {
        let text = """
            system/com.bbugyi.roost-failsafe = {
            \tactive count = 0
            \tpath = /Library/LaunchDaemons/com.bbugyi.roost-failsafe.plist
            \tstate = not running
            \tprogram = /usr/local/libexec/roost/roostd
            \truns = 113
            \tlast exit code = 0
            \trun interval = 60 seconds
            \tendpoints = {
            \t\t"x" = {
            \t\t\tstate = active
            \t\t}
            \t}
            }
            """
        let job = LaunchdJob.parse(text)
        #expect(
            job == LaunchdJob(running: false, runs: 113, lastExitCode: 0, runIntervalSeconds: 60))
        let running = LaunchdJob.parse("x = {\n\tstate = running\n\tpid = 98481\n}\n")
        #expect(running?.running == true)
        #expect(running?.pid == 98481)
        #expect(LaunchdJob.parse("Could not find service") == nil)
        #expect(
            LaunchdJob.parse("x = {\n\tstate = exited\n\tlast exit code = 78: EX_CONFIG\n}")?
                .lastExitCode == 78)
    }

    @Test func probeParsers() {
        let ioreg = """
            +-o IOPMrootDomain  <class IOPMrootDomain>
                {
                  "AppleClamshellState" = No
                  "SleepDisabled" = Yes
                }
            """
        #expect(SystemDoctorFacts.parseSleepDisabled(ioreg) == .on)
        #expect(
            SystemDoctorFacts.parseSleepDisabled(ioreg.replacingOccurrences(of: "Yes", with: "No"))
                == .off)
        #expect(SystemDoctorFacts.parseSleepDisabled("nothing") == .unknown)
        #expect(
            SystemDoctorFacts.parseRemoteLogin(
                "disabled services = {\n\t\"com.openssh.sshd\" => enabled\n}")
                == true)
        #expect(SystemDoctorFacts.parseRemoteLogin("\t\"com.openssh.sshd\" => disabled") == false)
        #expect(SystemDoctorFacts.parseRemoteLogin("\t\"com.openssh.sshd\" => true") == false)
        #expect(SystemDoctorFacts.parseRemoteLogin("\t\"com.apple.other\" => true") == nil)
        #expect(
            ScreenLockFacts.parse(
                "2026-11-29 13:41:03.332 sysadminctl[65429:45932679] screenLock delay is immediate")
                == .immediate)
        #expect(ScreenLockFacts.parse("screenLock delay is 300 seconds") == .delay(seconds: 300))
        #expect(ScreenLockFacts.parse("screenLock is off") == .off)
        #expect(ScreenLockFacts.parse("You need administrator access") == .unknown)
        #expect(
            HeartbeatFacts.parse(
                Data(#"{"pid":98481,"wall_epoch":1795977658.7465491,"generation":5}"#.utf8))
                == HeartbeatFacts(wallEpoch: 1_795_977_658.7465491, pid: 98481))
    }

    @Test func processCaptureDrainsOutputAndEnforcesTheTimeout() throws {
        let echo = try #require(ProcessCapture.run(["/bin/sh", "-c", "echo out; echo err >&2"]))
        #expect(echo.status == 0)
        #expect(echo.stdout == "out\n")
        #expect(echo.stderr == "err\n")
        let big = try #require(
            ProcessCapture.run(["/bin/sh", "-c", "head -c 300000 /dev/zero | tr '\\0' x"]))
        #expect(big.stdout.count == 300_000)
        let slow = try #require(ProcessCapture.run(["/bin/sleep", "5"], timeout: 0.2))
        #expect(slow.timedOut)
        #expect(ProcessCapture.run(["/nonexistent/binary"]) == nil)
    }

    // MARK: Fixtures

    func green() -> DoctorFacts {
        DoctorFacts(
            now: now, uid: 503, osVersion: "26.5", osBuild: "25F71",
            daemonJob: LaunchdJob(running: true, pid: 98481),
            socketExists: true,
            snapshot: StateSnapshot(
                daemon: DaemonInfo(version: RoostCLI.version), active: false,
                battery: BatterySnapshot(percent: 71), lid: "open", thermal: "nominal"),
            heartbeat: HeartbeatFacts(wallEpoch: now.timeIntervalSince1970 - 3, pid: 98481),
            failsafeJob: LaunchdJob(
                running: false, runs: 113, lastExitCode: 0, runIntervalSeconds: 60),
            failsafeStamp: FailsafeStamp(
                epoch: Int64(now.timeIntervalSince1970) - 42, action: "no_record", exitCode: 0),
            policy: PolicyFacts(maxDurationSeconds: 28800, minFloorPercent: 10, ownerUID: 503),
            flag: .off,
            amphetamine: AmphetamineFacts(running: true, closedDisplayMode: false),
            remoteLogin: true,
            tailscale: TailscaleFacts(
                installed: true, processRunning: true, backendState: "Running",
                address: "100.108.201.99"),
            appInstalled: true,
            appJob: LaunchdJob(running: true, pid: 43383),
            notifications: NotificationFacts(authorization: "authorized", alertStyle: "alert"),
            screenLock: .immediate)
    }

    func broken() -> DoctorFacts {
        DoctorFacts(
            now: now, uid: 503, osVersion: "26.5", osBuild: "25F71",
            daemonJob: nil, socketExists: false, snapshot: nil, socketError: "nothing is listening",
            heartbeat: HeartbeatFacts(wallEpoch: now.timeIntervalSince1970 - 3600),
            failsafeJob: LaunchdJob(running: false, runIntervalSeconds: 60),
            failsafeStamp: nil, policy: nil, flag: .on,
            amphetamine: AmphetamineFacts(
                running: true, closedDisplayMode: true, powerProtectInstalled: true),
            lidAwakeRunning: true, remoteLogin: false,
            tailscale: TailscaleFacts(
                installed: true, processRunning: true, backendState: "Stopped"),
            appInstalled: true, appJob: LaunchdJob(running: false),
            notifications: NotificationFacts(authorization: "not_determined", alertStyle: "none"),
            screenLock: .delay(seconds: 300),
            lastDrill: attestation(passed: true, osVersion: "26.4"))
    }

    func attestation(passed: Bool, osVersion: String) -> DrillAttestation {
        DrillAttestation(
            at: "2026-11-29T18:40:00Z", host: "Kellys-MacBook-Pro", osVersion: osVersion,
            osBuild: "25F71", roostVersion: RoostCLI.version, sessionID: "s",
            steps: [
                DrillStep(id: "held_awake", title: "held awake with the lid closed", passed: true),
                DrillStep(id: "lock_screen", title: "the lock screen appeared", passed: passed),
            ])
    }

    private func doctor(_ arguments: [String], facts: DoctorFacts) -> CLIResult {
        RoostCLI.execute(
            CLIInvocation(
                arguments: arguments, environment: [:], now: now, locale: locale,
                timeZone: timeZone, stdoutIsTTY: false, terminalWidth: 80,
                client: StaticClient(), config: Config(), configPath: "/tmp/roost-test.toml",
                configExists: false, doctorFacts: FixedFacts(facts: facts)))
    }

    private func assertGolden(
        _ name: String, _ actual: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Goldens")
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

struct FixedFacts: DoctorFactsSource {
    var facts: DoctorFacts

    func gather(client: any DaemonClient, environment: [String: String], now: Date)
        -> DoctorFacts
    {
        facts
    }
}

private struct StaticClient: DaemonClient {
    func send(_ request: Request) throws -> Response {
        Response(id: request.id, state: StateSnapshot())
    }

    func subscribe(_ request: Request) throws -> [Response] { [try send(request)] }

    func stream(_ request: Request, onResponse: @escaping @Sendable (Response) -> Bool) throws {
        _ = onResponse(try send(request))
    }
}
