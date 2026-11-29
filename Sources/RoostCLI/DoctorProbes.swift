import Foundation
import RoostCore
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Production observations. Every probe is read-only, runs a fixed argv with a
/// fixed PATH and a timeout, and never needs root.
public struct SystemDoctorFacts: DoctorFactsSource {
    public var layout: MachineLayout
    public var homeDirectory: String

    public init(layout: MachineLayout = .production, homeDirectory: String = NSHomeDirectory()) {
        self.layout = layout
        self.homeDirectory = homeDirectory
    }

    public func gather(client: any DaemonClient, environment: [String: String], now: Date)
        -> DoctorFacts
    {
        let uid = UInt32(getuid())
        var facts = DoctorFacts(now: now, uid: uid)
        let version = Self.systemVersion()
        facts.osVersion = version?.version
        facts.osBuild = version?.build
        facts.overSSH = !(environment["SSH_CONNECTION"] ?? "").isEmpty

        // Install.
        facts.socketExists = FileManager.default.fileExists(atPath: layout.socketURL.path)
        do {
            let response = try client.send(Request(operation: .status))
            if response.state.daemon.reachable {
                facts.snapshot = response.state
            } else {
                facts.socketError = "roostd isn't reachable"
            }
        } catch CLIClientError.notRunning {
            facts.socketError = "nothing is listening"
        } catch CLIClientError.transport(let message) {
            facts.socketError = message
        } catch {
            facts.socketError = String(describing: error)
        }
        facts.heartbeat = (try? Data(contentsOf: layout.heartbeatURL)).flatMap(
            HeartbeatFacts.parse)
        facts.failsafeStamp = (try? String(contentsOf: layout.failsafeStampURL, encoding: .utf8))
            .flatMap(FailsafeStamp.parse)
        if let data = try? Data(contentsOf: layout.policyURL),
            let policy = try? JSONDecoder().decode(PolicyFile.self, from: data)
        {
            let clamped = policy.makePolicy()
            facts.policy = PolicyFacts(
                maxDurationSeconds: clamped.maxDuration, minFloorPercent: clamped.minFloor,
                ownerUID: policy.ownerUID)
        }
        facts.daemonJob = Self.launchdJob("system/\(MachineLayout.roostdLabel)")
        facts.failsafeJob = Self.launchdJob("system/\(MachineLayout.failsafeLabel)")

        // Sleep override.
        facts.flag = Self.sleepDisabled()
        let processes = Self.processNames()
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: "/Applications/Amphetamine.app") {
            facts.amphetamine = AmphetamineFacts(
                running: processes.contains("Amphetamine"),
                closedDisplayMode: Self.amphetamineClosedDisplayMode(),
                powerProtectInstalled: Self.powerProtectInstalled())
        }
        facts.lidAwakeRunning = processes.contains("LidAwake")

        // Reachability.
        facts.remoteLogin = Self.remoteLoginEnabled()
        facts.tailscale = Self.tailscale(processes: processes)

        // Notifications.
        let appExecutable = layout.appExecutablePath
        facts.appInstalled = fileManager.isExecutableFile(atPath: appExecutable)
        facts.appJob = Self.launchdJob("gui/\(uid)/\(MachineLayout.appLabel)")
        if facts.appInstalled {
            facts.notifications = Self.notificationStatus(executable: appExecutable)
        }

        // Security and proof.
        facts.screenLock = Self.screenLock()
        facts.lastDrill = DrillLog.latest(
            at: DrillLog.path(environment: environment, homeDirectory: homeDirectory))
        return facts
    }

    static func systemVersion() -> (version: String, build: String?)? {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist")
        guard let data = try? Data(contentsOf: url),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
            let version = plist["ProductVersion"] as? String
        else { return nil }
        return (version, plist["ProductBuildVersion"] as? String)
    }

    static func launchdJob(_ target: String) -> LaunchdJob? {
        guard let result = ProcessCapture.run(["/bin/launchctl", "print", target], timeout: 5),
            result.status == 0
        else { return nil }
        return LaunchdJob.parse(result.stdout)
    }

    /// `SleepDisabled` from the IORegistry text dump (it never appears in `pmset -g`).
    static func sleepDisabled() -> FlagState {
        guard
            let result = ProcessCapture.run(
                ["/usr/sbin/ioreg", "-r", "-c", "IOPMrootDomain", "-d", "1"], timeout: 5),
            result.status == 0
        else { return .unknown }
        return parseSleepDisabled(result.stdout)
    }

    static func parseSleepDisabled(_ text: String) -> FlagState {
        for line in text.split(separator: "\n") where line.contains("\"SleepDisabled\"") {
            guard let value = line.split(separator: "=").last?.trimmingCharacters(in: .whitespaces)
            else { continue }
            switch value.lowercased() {
            case "yes", "1", "true": return .on
            case "no", "0", "false": return .off
            default: return .unknown
            }
        }
        return .unknown
    }

    /// Executable base names of every running process, from one `ps` call.
    static func processNames() -> Set<String> {
        guard let result = ProcessCapture.run(["/bin/ps", "-axo", "comm="], timeout: 5),
            result.status == 0
        else { return [] }
        var names = Set<String>()
        for line in result.stdout.split(separator: "\n") {
            let path = line.trimmingCharacters(in: .whitespaces)
            if let base = path.split(separator: "/").last { names.insert(String(base)) }
        }
        return names
    }

    static func amphetamineClosedDisplayMode() -> Bool? {
        guard
            let result = ProcessCapture.run(
                ["/usr/bin/defaults", "read", "com.if.Amphetamine", "Allow Closed-Display Sleep"],
                timeout: 5),
            result.status == 0
        else { return nil }
        switch result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": return false
        case "0": return true
        default: return nil
        }
    }

    static func powerProtectInstalled() -> Bool {
        let directories = ["/Library/LaunchDaemons", "/Library/PrivilegedHelperTools"]
        for directory in directories {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            for name in names {
                let squashed = name.lowercased().filter { $0.isLetter }
                if squashed.contains("powerprotect") { return true }
            }
        }
        return false
    }

    static func remoteLoginEnabled() -> Bool? {
        guard
            let result = ProcessCapture.run(
                ["/bin/launchctl", "print-disabled", "system"], timeout: 5),
            result.status == 0
        else { return nil }
        return parseRemoteLogin(result.stdout)
    }

    /// `"com.openssh.sshd" => enabled|disabled` (older releases print `false|true`).
    static func parseRemoteLogin(_ text: String) -> Bool? {
        for line in text.split(separator: "\n") where line.contains("\"com.openssh.sshd\"") {
            let value = line.split(separator: ">").last?.trimmingCharacters(in: .whitespaces)
            switch value {
            case "enabled", "false": return true
            case "disabled", "true": return false
            default: return nil
            }
        }
        return nil
    }

    static func tailscale(processes: Set<String>) -> TailscaleFacts {
        let cli = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        let installed = FileManager.default.isExecutableFile(atPath: cli)
        var facts = TailscaleFacts(
            installed: installed,
            processRunning: processes.contains("Tailscale") || processes.contains("tailscaled"))
        // The app binary acts as the CLI only when TERM is set; without it, it
        // tries to launch the GUI.
        guard installed,
            let result = ProcessCapture.run(
                [cli, "status", "--json"], timeout: 5,
                environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb"]),
            let object = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
                as? [String: Any]
        else { return facts }
        facts.backendState = object["BackendState"] as? String
        facts.address = (object["TailscaleIPs"] as? [String])?.first
        return facts
    }

    static func notificationStatus(executable: String) -> NotificationFacts? {
        guard
            let result = ProcessCapture.run(
                [executable, "--notification-status", "--json"], timeout: 10),
            result.status == 0,
            let object = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
                as? [String: Any],
            let authorization = object["authorization"] as? String
        else { return nil }
        return NotificationFacts(
            authorization: authorization,
            alertStyle: object["alert_style"] as? String ?? "unknown")
    }

    static func screenLock() -> ScreenLockFacts {
        guard
            let result = ProcessCapture.run(
                ["/usr/sbin/sysadminctl", "-screenLock", "status"], timeout: 10)
        else { return .unknown }
        return ScreenLockFacts.parse(result.stderr + "\n" + result.stdout)
    }
}
