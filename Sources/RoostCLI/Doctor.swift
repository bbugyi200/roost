import Foundation
import RoostCore
import RoostIPC

// MARK: - Report model

public enum DoctorStatus: String, Codable, Equatable, Sendable {
    case ok
    case warn
    case fail
}

public enum DoctorSection: String, Codable, CaseIterable, Equatable, Sendable {
    case install
    case sleepOverride = "sleep_override"
    case reachability
    case notifications
    case security
    case proof

    public var title: String {
        switch self {
        case .install: "Install"
        case .sleepOverride: "Sleep override"
        case .reachability: "Reachability"
        case .notifications: "Notifications"
        case .security: "Security"
        case .proof: "Proof"
        }
    }
}

public struct DoctorCheck: Codable, Equatable, Sendable {
    public var id: String
    public var section: DoctorSection
    public var status: DoctorStatus
    public var title: String
    public var detail: String?
    public var fix: String?

    public init(
        id: String, section: DoctorSection, status: DoctorStatus, title: String,
        detail: String? = nil, fix: String? = nil
    ) {
        self.id = id
        self.section = section
        self.status = status
        self.title = title
        self.detail = detail
        self.fix = fix
    }
}

public struct DoctorReport: Codable, Equatable, Sendable {
    public struct Counts: Codable, Equatable, Sendable {
        public var ok: Int
        public var warn: Int
        public var fail: Int
    }

    public var schemaVersion: Int
    public var version: String
    public var osVersion: String?
    public var osBuild: String?
    public var ok: Bool
    public var counts: Counts
    public var checks: [DoctorCheck]

    public init(version: String, osVersion: String?, osBuild: String?, checks: [DoctorCheck]) {
        self.schemaVersion = 1
        self.version = version
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.checks = checks
        self.counts = Counts(
            ok: checks.filter { $0.status == .ok }.count,
            warn: checks.filter { $0.status == .warn }.count,
            fail: checks.filter { $0.status == .fail }.count)
        self.ok = counts.fail == 0
    }

    /// Exit 1 only on `✗`.
    public var exitCode: Int32 { ok ? 0 : 1 }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case version
        case osVersion = "os_version"
        case osBuild = "os_build"
        case ok
        case counts
        case checks
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(version, forKey: .version)
        try container.encode(osVersion, forKey: .osVersion)
        try container.encode(osBuild, forKey: .osBuild)
        try container.encode(ok, forKey: .ok)
        try container.encode(counts, forKey: .counts)
        try container.encode(checks, forKey: .checks)
    }
}

// MARK: - Observations

/// One `launchctl print` job, reduced to the fields doctor reads.
public struct LaunchdJob: Equatable, Sendable {
    public var running: Bool
    public var pid: Int?
    public var runs: Int?
    public var lastExitCode: Int?
    public var runIntervalSeconds: Int?

    public init(
        running: Bool, pid: Int? = nil, runs: Int? = nil, lastExitCode: Int? = nil,
        runIntervalSeconds: Int? = nil
    ) {
        self.running = running
        self.pid = pid
        self.runs = runs
        self.lastExitCode = lastExitCode
        self.runIntervalSeconds = runIntervalSeconds
    }

    /// Parses the top-level properties of `launchctl print <target>`. Nested
    /// blocks (endpoints, sockets) are indented deeper and are ignored.
    public static func parse(_ text: String) -> LaunchdJob? {
        var fields: [String: String] = [:]
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t") else { continue }
            let body = line.dropFirst()
            guard let range = body.range(of: " = ") else { continue }
            let key = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let value = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if fields[key] == nil { fields[key] = value }
        }
        guard let state = fields["state"] else { return nil }
        return LaunchdJob(
            running: state == "running",
            pid: fields["pid"].flatMap(leadingInt),
            runs: fields["runs"].flatMap(leadingInt),
            lastExitCode: fields["last exit code"].flatMap(leadingInt),
            runIntervalSeconds: fields["run interval"].flatMap(leadingInt))
    }

    /// `78: EX_CONFIG` → 78, `60 seconds` → 60, `-15` → -15.
    static func leadingInt(_ text: String) -> Int? {
        var digits = ""
        for character in text {
            if character.isNumber || (digits.isEmpty && character == "-") {
                digits.append(character)
            } else {
                break
            }
        }
        return Int(digits)
    }
}

public struct HeartbeatFacts: Equatable, Sendable {
    public var wallEpoch: Double
    public var pid: Int?

    public init(wallEpoch: Double, pid: Int? = nil) {
        self.wallEpoch = wallEpoch
        self.pid = pid
    }

    public static func parse(_ data: Data) -> HeartbeatFacts? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let epoch = (object["wall_epoch"] as? NSNumber)?.doubleValue
        else { return nil }
        return HeartbeatFacts(wallEpoch: epoch, pid: (object["pid"] as? NSNumber)?.intValue)
    }
}

public struct PolicyFacts: Equatable, Sendable {
    public var maxDurationSeconds: TimeInterval
    public var minFloorPercent: Int
    public var ownerUID: UInt32?

    public init(maxDurationSeconds: TimeInterval, minFloorPercent: Int, ownerUID: UInt32?) {
        self.maxDurationSeconds = maxDurationSeconds
        self.minFloorPercent = minFloorPercent
        self.ownerUID = ownerUID
    }
}

public struct AmphetamineFacts: Equatable, Sendable {
    public var running: Bool
    /// `true` when "Allow Closed-Display Sleep" is off, so Amphetamine keeps a
    /// closed Mac awake on its own. `nil` when the setting could not be read.
    public var closedDisplayMode: Bool?
    public var powerProtectInstalled: Bool

    public init(running: Bool, closedDisplayMode: Bool?, powerProtectInstalled: Bool = false) {
        self.running = running
        self.closedDisplayMode = closedDisplayMode
        self.powerProtectInstalled = powerProtectInstalled
    }
}

public struct TailscaleFacts: Equatable, Sendable {
    public var installed: Bool
    public var processRunning: Bool
    /// `BackendState` from `tailscale status --json` (`Running`, `Stopped`, …).
    public var backendState: String?
    public var address: String?

    public init(
        installed: Bool, processRunning: Bool, backendState: String? = nil, address: String? = nil
    ) {
        self.installed = installed
        self.processRunning = processRunning
        self.backendState = backendState
        self.address = address
    }
}

public struct NotificationFacts: Equatable, Sendable {
    public var authorization: String
    public var alertStyle: String

    public init(authorization: String, alertStyle: String) {
        self.authorization = authorization
        self.alertStyle = alertStyle
    }
}

public enum ScreenLockFacts: Equatable, Sendable {
    case immediate
    case delay(seconds: Int)
    case off
    case unknown

    /// Parses `sysadminctl -screenLock status` (it reports on stderr).
    public static func parse(_ text: String) -> ScreenLockFacts {
        let lower = text.lowercased()
        if lower.contains("screenlock delay is immediate") { return .immediate }
        if lower.contains("screenlock is off") { return .off }
        if let range = lower.range(of: "screenlock delay is ") {
            let rest = lower[range.upperBound...]
            let digits = rest.prefix { $0.isNumber }
            if let seconds = Int(digits) {
                return seconds == 0 ? .immediate : .delay(seconds: seconds)
            }
        }
        return .unknown
    }
}

/// Everything doctor looked at, gathered once. Checks are a pure function of
/// these facts so the screen is golden-tested on Linux.
public struct DoctorFacts: Equatable, Sendable {
    public var now: Date
    public var uid: UInt32
    public var osVersion: String?
    public var osBuild: String?
    public var overSSH: Bool

    public var daemonJob: LaunchdJob?
    public var socketExists: Bool
    public var snapshot: StateSnapshot?
    public var socketError: String?
    public var heartbeat: HeartbeatFacts?
    public var failsafeJob: LaunchdJob?
    public var failsafeStamp: FailsafeStamp?
    public var policy: PolicyFacts?

    public var flag: FlagState
    public var amphetamine: AmphetamineFacts?
    public var lidAwakeRunning: Bool

    public var remoteLogin: Bool?
    public var tailscale: TailscaleFacts

    public var appInstalled: Bool
    public var appJob: LaunchdJob?
    public var notifications: NotificationFacts?

    public var screenLock: ScreenLockFacts
    public var lastDrill: DrillAttestation?

    public init(
        now: Date,
        uid: UInt32 = 501,
        osVersion: String? = nil,
        osBuild: String? = nil,
        overSSH: Bool = false,
        daemonJob: LaunchdJob? = nil,
        socketExists: Bool = false,
        snapshot: StateSnapshot? = nil,
        socketError: String? = nil,
        heartbeat: HeartbeatFacts? = nil,
        failsafeJob: LaunchdJob? = nil,
        failsafeStamp: FailsafeStamp? = nil,
        policy: PolicyFacts? = nil,
        flag: FlagState = .unknown,
        amphetamine: AmphetamineFacts? = nil,
        lidAwakeRunning: Bool = false,
        remoteLogin: Bool? = nil,
        tailscale: TailscaleFacts = TailscaleFacts(installed: false, processRunning: false),
        appInstalled: Bool = false,
        appJob: LaunchdJob? = nil,
        notifications: NotificationFacts? = nil,
        screenLock: ScreenLockFacts = .unknown,
        lastDrill: DrillAttestation? = nil
    ) {
        self.now = now
        self.uid = uid
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.overSSH = overSSH
        self.daemonJob = daemonJob
        self.socketExists = socketExists
        self.snapshot = snapshot
        self.socketError = socketError
        self.heartbeat = heartbeat
        self.failsafeJob = failsafeJob
        self.failsafeStamp = failsafeStamp
        self.policy = policy
        self.flag = flag
        self.amphetamine = amphetamine
        self.lidAwakeRunning = lidAwakeRunning
        self.remoteLogin = remoteLogin
        self.tailscale = tailscale
        self.appInstalled = appInstalled
        self.appJob = appJob
        self.notifications = notifications
        self.screenLock = screenLock
        self.lastDrill = lastDrill
    }
}

/// Supplies doctor's observations. Production probes the Mac; tests inject facts.
public protocol DoctorFactsSource: Sendable {
    func gather(client: any DaemonClient, environment: [String: String], now: Date) -> DoctorFacts
}

// MARK: - Checks

public enum Doctor {
    public static let failsafeStaleAfter: TimeInterval = 150
    public static let heartbeatWarnAfter: TimeInterval = 20
    public static let heartbeatFailAfter: TimeInterval = 90

    static let roostdTarget = "system/\(MachineLayout.roostdLabel)"
    static let failsafeTarget = "system/\(MachineLayout.failsafeLabel)"

    public static func report(
        _ facts: DoctorFacts, locale: Locale = .current, timeZone: TimeZone = .current,
        includeProof: Bool = true
    ) -> DoctorReport {
        let times = DoctorTimes(locale: locale, timeZone: timeZone)
        var checks =
            install(facts) + sleepOverride(facts, times: times) + reachability(facts)
            + notifications(facts) + security(facts)
        if includeProof { checks += proof(facts, times: times) }
        return DoctorReport(
            version: RoostCLI.version, osVersion: facts.osVersion, osBuild: facts.osBuild,
            checks: checks)
    }

    // MARK: Install

    static func install(_ facts: DoctorFacts) -> [DoctorCheck] {
        var checks: [DoctorCheck] = []
        let section = DoctorSection.install
        if let job = facts.daemonJob {
            if job.running {
                checks.append(
                    DoctorCheck(
                        id: "install.daemon", section: section, status: .ok,
                        title: "roostd is running", detail: job.pid.map { "pid \($0)" }))
            } else {
                checks.append(
                    DoctorCheck(
                        id: "install.daemon", section: section, status: .fail,
                        title: "roostd is loaded but not running",
                        detail: job.lastExitCode.map { "last exit code \($0)" },
                        fix: "sudo launchctl kickstart -k \(roostdTarget)"))
            }
        } else {
            checks.append(
                DoctorCheck(
                    id: "install.daemon", section: section, status: .fail,
                    title: "roostd isn't loaded", fix: "sudo roost install"))
        }

        if let snapshot = facts.snapshot, snapshot.daemon.reachable {
            if snapshot.daemon.version == RoostCLI.version {
                checks.append(
                    DoctorCheck(
                        id: "install.socket", section: section, status: .ok,
                        title: "the socket answers",
                        detail: "roostd \(snapshot.daemon.version) matches this CLI"))
            } else {
                checks.append(
                    DoctorCheck(
                        id: "install.socket", section: section, status: .fail,
                        title:
                            "roostd \(snapshot.daemon.version) doesn't match this CLI (\(RoostCLI.version))",
                        fix: "sudo roost install"))
            }
        } else {
            let missing = !facts.socketExists
            checks.append(
                DoctorCheck(
                    id: "install.socket", section: section, status: .fail,
                    title: missing ? "the socket is missing" : "the socket doesn't answer",
                    detail: missing ? MachineLayout.production.socketURL.path : facts.socketError,
                    fix: missing
                        ? "sudo roost install" : "sudo launchctl kickstart -k \(roostdTarget)"))
        }

        if let heartbeat = facts.heartbeat {
            let age = max(0, facts.now.timeIntervalSince1970 - heartbeat.wallEpoch)
            let words = span(age)
            if age <= heartbeatWarnAfter {
                checks.append(
                    DoctorCheck(
                        id: "install.heartbeat", section: section, status: .ok,
                        title: "the heartbeat is fresh", detail: ago(age)))
            } else if age <= heartbeatFailAfter {
                checks.append(
                    DoctorCheck(
                        id: "install.heartbeat", section: section, status: .warn,
                        title: "the heartbeat is \(words) old",
                        detail: "roostd writes it every 5s",
                        fix: "roost doctor (again in a minute)"))
            } else {
                checks.append(
                    DoctorCheck(
                        id: "install.heartbeat", section: section, status: .fail,
                        title: "the heartbeat is \(words) old",
                        detail: "the failsafe takes over past 90s",
                        fix: "sudo launchctl kickstart -k \(roostdTarget)"))
            }
        } else {
            checks.append(
                DoctorCheck(
                    id: "install.heartbeat", section: section, status: .fail,
                    title: "there's no heartbeat",
                    fix: "sudo launchctl kickstart -k \(roostdTarget)"))
        }

        checks.append(failsafeCheck(facts))

        if let policy = facts.policy {
            let summary =
                "\(Format.durationWords(policy.maxDurationSeconds)) cap · \(policy.minFloorPercent)% minimum floor"
            if let owner = policy.ownerUID, owner != facts.uid, facts.uid != 0 {
                checks.append(
                    DoctorCheck(
                        id: "install.policy", section: section, status: .warn,
                        title: "the policy belongs to uid \(owner), not you (uid \(facts.uid))",
                        detail: summary, fix: "sudo roost install"))
            } else {
                checks.append(
                    DoctorCheck(
                        id: "install.policy", section: section, status: .ok,
                        title: "the policy is readable",
                        detail: summary + (policy.ownerUID.map { " · owner uid \($0)" } ?? "")))
            }
        } else {
            checks.append(
                DoctorCheck(
                    id: "install.policy", section: section, status: .fail,
                    title: "the policy is missing or unreadable",
                    detail: "policy.json", fix: "sudo roost install"))
        }
        return checks
    }

    private static func failsafeCheck(_ facts: DoctorFacts) -> DoctorCheck {
        let section = DoctorSection.install
        guard let job = facts.failsafeJob else {
            return DoctorCheck(
                id: "install.failsafe", section: section, status: .fail,
                title: "the failsafe job isn't loaded", fix: "sudo roost install")
        }
        let interval = job.runIntervalSeconds.map { "every \($0)s" } ?? "scheduled"
        guard let stamp = facts.failsafeStamp else {
            return DoctorCheck(
                id: "install.failsafe", section: section, status: .warn,
                title: "the failsafe is loaded but hasn't recorded a run",
                detail: interval + (job.lastExitCode.map { " · last exit code \($0)" } ?? ""),
                fix: "sudo roost install")
        }
        let age = max(0, facts.now.timeIntervalSince(stamp.date))
        if age > failsafeStaleAfter {
            return DoctorCheck(
                id: "install.failsafe", section: section, status: .fail,
                title: "the failsafe last ran \(ago(age))", detail: interval,
                fix: "sudo launchctl kickstart \(failsafeTarget)")
        }
        if stamp.exitCode != 0 {
            return DoctorCheck(
                id: "install.failsafe", section: section, status: .warn,
                title: "the failsafe ran \(ago(age)) but exited \(stamp.exitCode)",
                detail: "\(stamp.action.replacingOccurrences(of: "_", with: " ")) · \(interval)",
                fix: "roost log")
        }
        return DoctorCheck(
            id: "install.failsafe", section: section, status: .ok,
            title: "the failsafe ran \(ago(age))", detail: interval)
    }

    // MARK: Sleep override

    static func sleepOverride(_ facts: DoctorFacts, times: DoctorTimes) -> [DoctorCheck] {
        let section = DoctorSection.sleepOverride
        var checks: [DoctorCheck] = []
        let active = facts.snapshot?.active == true
        let problem = facts.snapshot?.problem?.code
        switch facts.flag {
        case _ where problem == "clear_failed":
            checks.append(
                DoctorCheck(
                    id: "sleep.flag", section: section, status: .fail,
                    title: "roost couldn't clear SleepDisabled",
                    detail: "closing the lid won't sleep the Mac",
                    fix: "sudo pmset -a disablesleep 0"))
        case .on where active:
            let until = facts.snapshot?.session.flatMap { session in
                Date.parseISO(session.endsAt).map { "until \(times.clock($0))" }
            }
            checks.append(
                DoctorCheck(
                    id: "sleep.flag", section: section, status: .ok,
                    title: "SleepDisabled is on, owned by the running session", detail: until))
        case .on:
            checks.append(
                DoctorCheck(
                    id: "sleep.flag", section: section, status: .fail,
                    title: "a foreign SleepDisabled flag is on",
                    detail: "roost has no session and won't start",
                    fix: "sudo pmset -a disablesleep 0"))
        case .off where active:
            checks.append(
                DoctorCheck(
                    id: "sleep.flag", section: section, status: .warn,
                    title: "a session is running but SleepDisabled is off",
                    detail: "roostd ends it within seconds", fix: "roost status"))
        case .off:
            checks.append(
                DoctorCheck(
                    id: "sleep.flag", section: section, status: .ok,
                    title: "SleepDisabled is off", detail: "closing the lid sleeps the Mac"))
        case .unknown:
            checks.append(
                DoctorCheck(
                    id: "sleep.flag", section: section, status: .warn,
                    title: "SleepDisabled can't be read",
                    fix: "ioreg -r -c IOPMrootDomain -d 1 | grep SleepDisabled"))
        }

        var conflicts: [DoctorCheck] = []
        if let amphetamine = facts.amphetamine {
            if amphetamine.closedDisplayMode == true {
                conflicts.append(
                    DoctorCheck(
                        id: "sleep.conflicts.amphetamine", section: section, status: .warn,
                        title: "Amphetamine's closed-display mode is on",
                        detail: "it has no battery floor or timer",
                        fix: "in Amphetamine's settings, allow closed-display sleep"))
            }
            if amphetamine.powerProtectInstalled {
                conflicts.append(
                    DoctorCheck(
                        id: "sleep.conflicts.power_protect", section: section, status: .warn,
                        title: "Amphetamine Power Protect is installed",
                        detail: "it also changes closed-lid sleep",
                        fix: "remove it with Amphetamine Enhancer"))
            }
        }
        if facts.lidAwakeRunning {
            conflicts.append(
                DoctorCheck(
                    id: "sleep.conflicts.lidawake", section: section, status: .warn,
                    title: "LidAwake is running", detail: "it also writes SleepDisabled",
                    fix: "quit LidAwake"))
        }
        if conflicts.isEmpty {
            let detail: String? = facts.amphetamine.map { _ in
                "Amphetamine: closed-display mode off"
            }
            checks.append(
                DoctorCheck(
                    id: "sleep.conflicts", section: section, status: .ok,
                    title: "no other tool overrides lid sleep", detail: detail))
        } else {
            checks += conflicts
        }
        return checks
    }

    // MARK: Reachability

    static func reachability(_ facts: DoctorFacts) -> [DoctorCheck] {
        let section = DoctorSection.reachability
        var checks: [DoctorCheck] = []
        let sharing = "System Settings › General › Sharing › Remote Login"
        switch facts.remoteLogin ?? (facts.overSSH ? true : nil) {
        case true?:
            checks.append(
                DoctorCheck(
                    id: "reach.remote_login", section: section, status: .ok,
                    title: "Remote Login is on"))
        case false?:
            checks.append(
                DoctorCheck(
                    id: "reach.remote_login", section: section, status: .fail,
                    title: "Remote Login is off", detail: "agents can't SSH in", fix: sharing))
        case nil:
            checks.append(
                DoctorCheck(
                    id: "reach.remote_login", section: section, status: .warn,
                    title: "Remote Login can't be read", fix: sharing))
        }

        let tailscale = facts.tailscale
        if let state = tailscale.backendState {
            if state == "Running" {
                checks.append(
                    DoctorCheck(
                        id: "reach.tailscale", section: section, status: .ok,
                        title: "Tailscale is running", detail: tailscale.address))
            } else {
                checks.append(
                    DoctorCheck(
                        id: "reach.tailscale", section: section, status: .fail,
                        title: "Tailscale is \(state.lowercased())",
                        detail: "agents reach this Mac over the tailnet",
                        fix: "open -a Tailscale"))
            }
        } else if tailscale.processRunning {
            checks.append(
                DoctorCheck(
                    id: "reach.tailscale", section: section, status: .ok,
                    title: "Tailscale is running", detail: "its state couldn't be read"))
        } else if tailscale.installed {
            checks.append(
                DoctorCheck(
                    id: "reach.tailscale", section: section, status: .fail,
                    title: "Tailscale isn't running",
                    detail: "agents reach this Mac over the tailnet", fix: "open -a Tailscale"))
        } else {
            checks.append(
                DoctorCheck(
                    id: "reach.tailscale", section: section, status: .fail,
                    title: "Tailscale isn't installed",
                    detail: "agents reach this Mac over the tailnet",
                    fix: "install Tailscale from https://tailscale.com/download/mac"))
        }
        return checks
    }

    // MARK: Notifications

    static func notifications(_ facts: DoctorFacts) -> [DoctorCheck] {
        let section = DoctorSection.notifications
        var checks: [DoctorCheck] = []
        let agentTarget = "gui/\(facts.uid)/\(MachineLayout.appLabel)"
        if !facts.appInstalled {
            checks.append(
                DoctorCheck(
                    id: "notify.app", section: section, status: .fail,
                    title: "Roost.app isn't installed", fix: "sudo roost install"))
        } else if let job = facts.appJob {
            if job.running {
                checks.append(
                    DoctorCheck(
                        id: "notify.app", section: section, status: .ok,
                        title: "Roost.app is running", detail: job.pid.map { "pid \($0)" }))
            } else {
                checks.append(
                    DoctorCheck(
                        id: "notify.app", section: section, status: .fail,
                        title: "Roost.app isn't running",
                        detail: "the menu-bar icon and banners need it",
                        fix: "launchctl kickstart -k \(agentTarget)"))
            }
        } else {
            checks.append(
                DoctorCheck(
                    id: "notify.app", section: section, status: .fail,
                    title: "Roost.app's login agent isn't loaded", fix: "sudo roost install"))
        }

        let settings = "System Settings › Notifications › Roost"
        guard facts.appInstalled else { return checks }
        guard let notifications = facts.notifications else {
            checks.append(
                DoctorCheck(
                    id: "notify.authorization", section: section, status: .warn,
                    title: "notification settings can't be read",
                    fix: "\(MachineLayout.production.appExecutablePath) --notification-status"))
            return checks
        }
        switch notifications.authorization {
        case "authorized", "provisional":
            checks.append(
                DoctorCheck(
                    id: "notify.authorization", section: section, status: .ok,
                    title: "notifications are allowed"))
            switch notifications.alertStyle {
            case "alert":
                checks.append(
                    DoctorCheck(
                        id: "notify.style", section: section, status: .ok,
                        title: "the alert style is Persistent"))
            case "banner":
                checks.append(
                    DoctorCheck(
                        id: "notify.style", section: section, status: .warn,
                        title: "the alert style is Temporary",
                        detail: "banners vanish after a few seconds",
                        fix: "\(settings) › Alert Style: Persistent"))
            default:
                checks.append(
                    DoctorCheck(
                        id: "notify.style", section: section, status: .fail,
                        title: "Roost's alerts are hidden",
                        detail: "alert style \(notifications.alertStyle)",
                        fix: "\(settings) › Alert Style: Persistent"))
            }
        case "not_determined":
            checks.append(
                DoctorCheck(
                    id: "notify.authorization", section: section, status: .warn,
                    title: "notifications aren't allowed yet",
                    detail: "roostd falls back to plain banners",
                    fix: "open the Roost menu and click Allow notifications"))
        default:
            checks.append(
                DoctorCheck(
                    id: "notify.authorization", section: section, status: .fail,
                    title: "notifications are off for Roost",
                    detail: "authorization \(notifications.authorization)",
                    fix: "\(settings) › Allow notifications"))
        }
        return checks
    }

    // MARK: Security

    static func security(_ facts: DoctorFacts) -> [DoctorCheck] {
        let section = DoctorSection.security
        let fix = "System Settings › Lock Screen › Require password: Immediately"
        switch facts.screenLock {
        case .immediate:
            return [
                DoctorCheck(
                    id: "security.screen_lock", section: section, status: .ok,
                    title: "the screen locks immediately")
            ]
        case .delay(let seconds):
            return [
                DoctorCheck(
                    id: "security.screen_lock", section: section, status: .fail,
                    title:
                        "the screen locks \(Format.durationWords(TimeInterval(seconds))) after sleep",
                    detail: "it should lock at once", fix: fix)
            ]
        case .off:
            return [
                DoctorCheck(
                    id: "security.screen_lock", section: section, status: .fail,
                    title: "the screen lock is off",
                    detail: "it should lock at once", fix: fix)
            ]
        case .unknown:
            return [
                DoctorCheck(
                    id: "security.screen_lock", section: section, status: .warn,
                    title: "the screen lock setting can't be read",
                    fix: "sysadminctl -screenLock status")
            ]
        }
    }

    // MARK: Proof

    static func proof(_ facts: DoctorFacts, times: DoctorTimes) -> [DoctorCheck] {
        let section = DoctorSection.proof
        let fix = "roost drill   (at the Mac, lid open, on a desk)"
        guard let drill = facts.lastDrill else {
            return [
                DoctorCheck(
                    id: "proof.drill", section: section, status: .warn,
                    title: "no drill on record", fix: fix)
            ]
        }
        let when = Date.parseISO(drill.at).map { times.day($0) } ?? drill.at
        let ranOn = "\(when) on macOS \(drill.osVersion)"
        if !drill.passed {
            return [
                DoctorCheck(
                    id: "proof.drill", section: section, status: .fail,
                    title: "the last drill failed",
                    detail: ([ranOn] + drill.failedSteps).joined(separator: " · "), fix: fix)
            ]
        }
        if let current = facts.osVersion, current != drill.osVersion {
            return [
                DoctorCheck(
                    id: "proof.drill", section: section, status: .warn,
                    title: "the last drill ran on an older macOS",
                    detail: "macOS \(drill.osVersion) on \(when); now \(current)", fix: fix)
            ]
        }
        return [
            DoctorCheck(
                id: "proof.drill", section: section, status: .ok, title: "the last drill passed",
                detail: ranOn)
        ]
    }

    /// `42s`, `5m`, `1h 3m`.
    static func span(_ seconds: TimeInterval) -> String {
        let value = max(seconds, 0).rounded()
        if value < 60 { return "\(Int(value))s" }
        return Format.durationWords(value)
    }

    private static func ago(_ seconds: TimeInterval) -> String {
        "\(span(seconds)) ago"
    }
}

struct DoctorTimes: Sendable {
    var locale: Locale
    var timeZone: TimeZone

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }

    func clock(_ date: Date) -> String {
        Format.clock(date, locale: locale, timeZone: timeZone, calendar: calendar)
    }

    /// `Sun Nov 29`.
    func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.calendar = calendar
        formatter.dateFormat = "EEE MMM d"
        return formatter.string(from: date)
    }
}

// MARK: - Rendering

extension Renderer {
    public static func doctor(_ report: DoctorReport, context: RenderContext) -> String {
        let theme = context.theme
        var header = "roost doctor\(theme.separator)roost \(report.version)"
        if let os = report.osVersion {
            header += "\(theme.separator)macOS \(os)"
            if let build = report.osBuild { header += " (\(build))" }
        }
        var lines = [" \(header)"]
        for section in DoctorSection.allCases {
            let checks = report.checks.filter { $0.section == section }
            guard !checks.isEmpty else { continue }
            lines.append("")
            lines.append(" \(section.title)")
            for check in checks {
                lines.append(doctorLine(check, theme: theme))
                if let fix = check.fix, check.status != .ok {
                    lines.append("  \(theme.hint(asciiSafe(fix, theme: theme)))")
                }
            }
        }
        lines.append("")
        lines.append(doctorSummary(report, theme: theme))
        return lines.joined(separator: "\n") + "\n"
    }

    static func doctorLine(_ check: DoctorCheck, theme: Theme) -> String {
        let glyph: String
        let role: Theme.Role
        switch check.status {
        case .ok: (glyph, role) = (theme.ok, .on)
        case .warn: (glyph, role) = (theme.warning, .ending)
        case .fail: (glyph, role) = (theme.fail, .problem)
        }
        var text = asciiSafe(check.title, theme: theme)
        if let detail = check.detail, !detail.isEmpty {
            text += theme.paint("\(theme.separator)\(asciiSafe(detail, theme: theme))", .dim)
        }
        return "  \(theme.line(glyph, text, role: role))"
    }

    /// Check copy uses ` · ` and `›`; ASCII output gets the theme's fallbacks.
    static func asciiSafe(_ text: String, theme: Theme) -> String {
        guard theme.ascii else { return text }
        return text.replacingOccurrences(of: " · ", with: theme.separator)
            .replacingOccurrences(of: "›", with: ">")
            .replacingOccurrences(of: "→", with: "->")
    }

    static func doctorSummary(_ report: DoctorReport, theme: Theme) -> String {
        let counts = report.counts
        func plural(_ count: Int, _ word: String) -> String {
            "\(count) \(word)\(count == 1 ? "" : "s")"
        }
        if counts.fail > 0 {
            var parts = [plural(counts.fail, "problem")]
            if counts.warn > 0 { parts.append(plural(counts.warn, "warning")) }
            parts.append("\(counts.ok) ok")
            return theme.line(
                theme.fail, parts.joined(separator: theme.separator), role: .problem)
        }
        if counts.warn > 0 {
            return theme.line(
                theme.warning,
                [plural(counts.warn, "warning"), "\(counts.ok) ok"].joined(
                    separator: theme.separator), role: .ending)
        }
        return theme.line(theme.ok, "all \(counts.ok) checks pass", role: .on)
    }
}

extension Date {
    static func parseISO(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let value = formatter.date(from: text) { return value }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
