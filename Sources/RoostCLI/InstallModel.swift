import Foundation
import RoostCore

public enum InstallKind: String, Sendable {
    case install
    case uninstall
}

public enum InstallActionKind: String, Codable, Sendable {
    case write
    case remove
    case bootout
    case bootstrap
    case kickstart
    case replaceBundle = "replace_bundle"
}

public struct InstallAction: Equatable, Sendable {
    public var kind: InstallActionKind
    public var path: String?
    public var label: String?
    /// launchd domain for bootout/bootstrap/kickstart. `nil` means the system
    /// domain and keeps the historical encoding, so system-only plan hashes
    /// stay stable.
    public var domain: String?

    public init(
        kind: InstallActionKind, path: String? = nil, label: String? = nil,
        domain: String? = nil
    ) {
        self.kind = kind
        self.path = path
        self.label = label
        self.domain = domain
    }

    public static func write(_ path: String) -> InstallAction {
        InstallAction(kind: .write, path: path)
    }

    public static func remove(_ path: String) -> InstallAction {
        InstallAction(kind: .remove, path: path)
    }

    public static func bootout(_ label: String, domain: String? = nil) -> InstallAction {
        InstallAction(kind: .bootout, label: label, domain: domain)
    }

    public static func bootstrap(
        label: String, plist: String, domain: String? = nil
    ) -> InstallAction {
        InstallAction(kind: .bootstrap, path: plist, label: label, domain: domain)
    }

    public static func kickstart(_ label: String, domain: String? = nil) -> InstallAction {
        InstallAction(kind: .kickstart, label: label, domain: domain)
    }

    public static func replaceBundle(_ path: String) -> InstallAction {
        InstallAction(kind: .replaceBundle, path: path)
    }
}

public struct DesiredFile: Equatable, Sendable {
    public var path: String
    public var contents: Data
    public var mode: UInt16
    public var uid: UInt32
    public var gid: UInt32

    public init(path: String, contents: Data, mode: UInt16, uid: UInt32, gid: UInt32) {
        self.path = path
        self.contents = contents
        self.mode = mode
        self.uid = uid
        self.gid = gid
    }

    public var contentSHA256: String { SHA256.hash(contents) }

    public var octalMode: String {
        String(format: "%04o", mode)
    }
}

public struct ObservedFile: Equatable, Sendable {
    public var path: String
    public var exists: Bool
    public var sha256: String?
    public var mode: UInt16?
    public var uid: UInt32?
    public var gid: UInt32?
    public var isDirectory: Bool
    public var contents: Data?

    public init(
        path: String,
        exists: Bool,
        sha256: String? = nil,
        mode: UInt16? = nil,
        uid: UInt32? = nil,
        gid: UInt32? = nil,
        isDirectory: Bool = false,
        contents: Data? = nil
    ) {
        self.path = path
        self.exists = exists
        self.sha256 = sha256
        self.mode = mode
        self.uid = uid
        self.gid = gid
        self.isDirectory = isDirectory
        self.contents = contents
    }

    public static func missing(_ path: String) -> ObservedFile {
        ObservedFile(path: path, exists: false)
    }
}

public struct InstallJob: Equatable, Sendable {
    public var label: String
    public var plistPath: String
    public var binaryPath: String
    /// launchd domain. `nil` means the system domain.
    public var domain: String?

    public init(label: String, plistPath: String, binaryPath: String, domain: String? = nil) {
        self.label = label
        self.plistPath = plistPath
        self.binaryPath = binaryPath
        self.domain = domain
    }
}

public struct InstallPlan: Equatable, Sendable {
    public var kind: InstallKind
    public var files: [DesiredFile]
    public var actions: [InstallAction]
    public var hash: String
    public var ownerUID: UInt32
    public var policy: PolicyFile
    public var observedPolicy: PolicyFile?
    public var fromDirectory: String
    /// True when the owner is root and the app half was skipped entirely.
    public var appSkipped: Bool
    /// The owner's `gui/<uid>` domain for the LaunchAgent, when planned.
    public var agentDomain: String?
    public var agentPlistPath: String?
    /// The previous owner's agent, when an installed policy points at a stale owner.
    public var previousAgentDomain: String?
    public var previousAgentPlistPath: String?
    public var appPath: String?
    /// True when the agent needs (re)loading but no `gui/<uid>` domain exists:
    /// launchd loads it at the next login instead.
    public var agentNextLogin: Bool

    public var converged: Bool { actions.isEmpty }
}

/// Portable input for the app half of the plan.
public struct InstallAppContext: Equatable, Sendable {
    /// Desired `/Applications/Roost.app/...` files, mapped from `--from`.
    public var appFiles: [DesiredFile]
    /// Installed absolute paths under `Roost.app` with no desired counterpart.
    public var appExtraPaths: [String]
    /// Desired agent plist, or `nil` when the app half is skipped.
    public var agentPlist: DesiredFile?
    public var agentPlistObserved: ObservedFile?
    public var agentLoaded: Bool
    public var guiAvailable: Bool
    /// Whether `/Applications/Roost.app` exists on disk (uninstall only).
    public var appInstalled: Bool
    /// True when the owner is root: no app files, no agent.
    public var skipped: Bool

    public init(
        appFiles: [DesiredFile] = [],
        appExtraPaths: [String] = [],
        agentPlist: DesiredFile? = nil,
        agentPlistObserved: ObservedFile? = nil,
        agentLoaded: Bool = false,
        guiAvailable: Bool = false,
        appInstalled: Bool = false,
        skipped: Bool = false
    ) {
        self.appFiles = appFiles
        self.appExtraPaths = appExtraPaths
        self.agentPlist = agentPlist
        self.agentPlistObserved = agentPlistObserved
        self.agentLoaded = agentLoaded
        self.guiAvailable = guiAvailable
        self.appInstalled = appInstalled
        self.skipped = skipped
    }

    public static var skippedApp: InstallAppContext {
        InstallAppContext(skipped: true)
    }
}

/// Observed LaunchAgent state for the owner stored in the existing policy.
struct InstallStaleAgentContext: Equatable, Sendable {
    var uid: UInt32
    var domain: String
    var plistPath: String
    var loaded: Bool
    var observed: ObservedFile
}

enum InstallPlanner {
    static func jobs(layout: MachineLayout) -> [InstallJob] {
        [
            InstallJob(
                label: MachineLayout.roostdLabel,
                plistPath: layout.roostdPlistURL.path,
                binaryPath: layout.daemonBinaryURL.path),
            InstallJob(
                label: MachineLayout.failsafeLabel,
                plistPath: layout.failsafePlistURL.path,
                binaryPath: layout.daemonBinaryURL.path),
        ]
    }

    static func agentJob(
        layout _: MachineLayout, plistPath: String, ownerUID: UInt32
    ) -> InstallJob {
        InstallJob(
            label: MachineLayout.appLabel,
            plistPath: plistPath,
            binaryPath: "",
            domain: MachineLayout.guiDomain(uid: ownerUID))
    }

    static func desiredFiles(
        layout: MachineLayout,
        binaries: InstallBinaries,
        policy: PolicyFile
    ) throws -> [DesiredFile] {
        let root = MachineLayout.rootUID
        let wheel = MachineLayout.wheelGID
        let policyBytes = try policy.encoded()
        return [
            DesiredFile(
                path: layout.cliBinaryURL.path, contents: binaries.roost,
                mode: MachineLayout.binaryMode, uid: root, gid: wheel),
            DesiredFile(
                path: layout.daemonBinaryURL.path, contents: binaries.roostd,
                mode: MachineLayout.binaryMode, uid: root, gid: wheel),
            DesiredFile(
                path: layout.roostdPlistURL.path,
                contents: Data(LaunchdPlist.roostd(layout: layout).utf8),
                mode: MachineLayout.plistMode, uid: root, gid: wheel),
            DesiredFile(
                path: layout.failsafePlistURL.path,
                contents: Data(LaunchdPlist.failsafe(layout: layout).utf8),
                mode: MachineLayout.plistMode, uid: root, gid: wheel),
            DesiredFile(
                path: layout.policyURL.path, contents: policyBytes,
                mode: MachineLayout.policyMode, uid: root, gid: wheel),
        ]
    }

    /// Maps every file under `--from/Roost.app` onto `/Applications/Roost.app`
    /// as root:wheel: 0755 for executables, 0644 for everything else. Bytes are
    /// copied exactly so the signature survives.
    static func desiredAppFiles(
        layout: MachineLayout, appFiles: [AppBundleFile]
    ) -> [DesiredFile] {
        let root = MachineLayout.rootUID
        let wheel = MachineLayout.wheelGID
        let base = layout.appURL.path
        return appFiles.map { file in
            DesiredFile(
                path: base + "/" + file.relativePath,
                contents: file.contents,
                mode: file.isExecutable ? MachineLayout.binaryMode : MachineLayout.plistMode,
                uid: root,
                gid: wheel)
        }
    }

    static func desiredAgentPlist(
        layout _: MachineLayout, plistPath: String, ownerUID: UInt32, ownerGID: UInt32,
        executablePath: String
    ) -> DesiredFile {
        DesiredFile(
            path: plistPath,
            contents: Data(LaunchdPlist.agent(executablePath: executablePath).utf8),
            mode: MachineLayout.plistMode,
            uid: ownerUID,
            gid: ownerGID)
    }

    static func plan(
        kind: InstallKind,
        desired: [DesiredFile],
        observed: [String: ObservedFile],
        loaded: Set<String>,
        layout: MachineLayout,
        ownerUID: UInt32,
        policy: PolicyFile,
        fromDirectory: String,
        app: InstallAppContext = .skippedApp,
        staleAgent: InstallStaleAgentContext? = nil
    ) -> InstallPlan {
        let jobs = jobs(layout: layout)
        let files: [DesiredFile]
        let actions: [InstallAction]
        let replace =
            kind == .install && !app.skipped
            ? bundleNeedsReplace(app, observed: observed) : false
        let plistWrite: Bool = {
            guard kind == .install, let plist = app.agentPlist else { return false }
            return needsWrite(plist, observed: app.agentPlistObserved)
        }()
        switch kind {
        case .install:
            files = desired + app.appFiles + (app.agentPlist.map { [$0] } ?? [])
            actions = installActions(
                desired: desired,
                observed: observed,
                loaded: loaded,
                jobs: jobs,
                layout: layout,
                ownerUID: ownerUID,
                app: app,
                staleAgent: staleAgent,
                replace: replace,
                plistWrite: plistWrite)
        case .uninstall:
            files = []
            actions = uninstallActions(
                observed: observed,
                loaded: loaded,
                jobs: jobs,
                layout: layout,
                ownerUID: ownerUID,
                app: app,
                staleAgent: staleAgent)
        }
        let observedPolicy: PolicyFile? = observed[layout.policyURL.path].flatMap { file in
            guard file.exists, let data = file.contents else { return nil }
            return try? JSONDecoder().decode(PolicyFile.self, from: data)
        }
        let agentDomain: String? =
            app.skipped ? nil : MachineLayout.guiDomain(uid: ownerUID)
        let agentNextLogin =
            kind == .install && !app.skipped && !app.guiAvailable
            && (replace || plistWrite || !app.agentLoaded)
        return InstallPlan(
            kind: kind,
            files: files,
            actions: actions,
            hash: PlanHash.compute(files: files, actions: actions),
            ownerUID: ownerUID,
            policy: policy,
            observedPolicy: observedPolicy,
            fromDirectory: fromDirectory,
            appSkipped: app.skipped,
            agentDomain: agentDomain,
            agentPlistPath: app.agentPlist?.path,
            previousAgentDomain: staleAgent?.domain,
            previousAgentPlistPath: staleAgent?.plistPath,
            appPath: app.skipped ? nil : layout.appURL.path,
            agentNextLogin: agentNextLogin
        )
    }

    static func needsWrite(_ desired: DesiredFile, observed: ObservedFile?) -> Bool {
        guard let observed, observed.exists else { return true }
        return observed.sha256 != desired.contentSHA256
            || observed.mode != desired.mode
            || observed.uid != desired.uid
            || observed.gid != desired.gid
    }

    /// True when the bundle must be replaced: any file missing or differing,
    /// or any extra file inside the installed tree.
    static func bundleNeedsReplace(_ app: InstallAppContext, observed: [String: ObservedFile])
        -> Bool
    {
        if !app.appExtraPaths.isEmpty { return true }
        for file in app.appFiles {
            if needsWrite(file, observed: observed[file.path]) { return true }
        }
        return false
    }

    private static func installActions(
        desired: [DesiredFile],
        observed: [String: ObservedFile],
        loaded: Set<String>,
        jobs: [InstallJob],
        layout: MachineLayout,
        ownerUID: UInt32,
        app: InstallAppContext,
        staleAgent: InstallStaleAgentContext?,
        replace: Bool,
        plistWrite: Bool
    ) -> [InstallAction] {
        let writes = desired.filter { needsWrite($0, observed: observed[$0.path]) }
        let writePaths = Set(writes.map(\.path))
        var changed: [InstallJob] = []
        for job in jobs {
            let jobChanged =
                writePaths.contains(job.binaryPath) || writePaths.contains(job.plistPath)
            if jobChanged && loaded.contains(job.label) {
                changed.append(job)
            }
        }
        let agentChanged = replace || plistWrite
        let domain = MachineLayout.guiDomain(uid: ownerUID)
        var actions: [InstallAction] = []
        for job in changed {
            actions.append(.bootout(job.label))
        }
        if agentChanged, app.agentLoaded {
            actions.append(.bootout(MachineLayout.appLabel, domain: domain))
        }
        if let staleAgent, staleAgent.loaded {
            actions.append(.bootout(MachineLayout.appLabel, domain: staleAgent.domain))
        }
        if let staleAgent,
            (observed[staleAgent.plistPath] ?? staleAgent.observed).exists
        {
            actions.append(.remove(staleAgent.plistPath))
        }
        for file in writes {
            actions.append(.write(file.path))
        }
        if replace {
            actions.append(.replaceBundle(layout.appURL.path))
        }
        if plistWrite, let plist = app.agentPlist {
            actions.append(.write(plist.path))
        }
        for job in jobs {
            let jobChanged =
                writePaths.contains(job.binaryPath) || writePaths.contains(job.plistPath)
            if jobChanged || !loaded.contains(job.label) {
                actions.append(.bootstrap(label: job.label, plist: job.plistPath))
                actions.append(.kickstart(job.label))
            }
        }
        if !app.skipped, app.guiAvailable, agentChanged || !app.agentLoaded,
            let plist = app.agentPlist
        {
            actions.append(
                .bootstrap(label: MachineLayout.appLabel, plist: plist.path, domain: domain))
            actions.append(.kickstart(MachineLayout.appLabel, domain: domain))
        }
        return actions
    }

    private static func uninstallActions(
        observed: [String: ObservedFile],
        loaded: Set<String>,
        jobs: [InstallJob],
        layout: MachineLayout,
        ownerUID: UInt32,
        app: InstallAppContext,
        staleAgent: InstallStaleAgentContext?
    ) -> [InstallAction] {
        var actions: [InstallAction] = []
        let domain = MachineLayout.guiDomain(uid: ownerUID)
        if let staleAgent, staleAgent.loaded {
            actions.append(.bootout(MachineLayout.appLabel, domain: staleAgent.domain))
        }
        if !app.skipped {
            if app.agentLoaded {
                actions.append(.bootout(MachineLayout.appLabel, domain: domain))
            }
            if let plist = app.agentPlist, observed[plist.path]?.exists == true {
                actions.append(.remove(plist.path))
            }
            if app.appInstalled {
                actions.append(.remove(layout.appURL.path))
            }
        }
        if let staleAgent,
            (observed[staleAgent.plistPath] ?? staleAgent.observed).exists
        {
            actions.append(.remove(staleAgent.plistPath))
        }
        for job in jobs where loaded.contains(job.label) {
            actions.append(.bootout(job.label))
        }
        let files = [
            layout.cliBinaryURL.path,
            layout.daemonBinaryURL.path,
            layout.roostdPlistURL.path,
            layout.failsafePlistURL.path,
            layout.policyURL.path,
        ]
        for path in files where observed[path]?.exists == true {
            actions.append(.remove(path))
        }
        let directories = [
            layout.daemonBinaryURL.deletingLastPathComponent().path,
            layout.policyDirectoryURL.path,
            layout.dbDirectoryURL.path,
            layout.runDirectoryURL.path,
        ]
        for path in directories where observed[path]?.exists == true {
            actions.append(.remove(path))
        }
        return actions
    }
}

enum PlanHash {
    static func compute(files: [DesiredFile], actions: [InstallAction]) -> String {
        SHA256.hash(Data(canonicalJSON(files: files, actions: actions).utf8))
    }

    static func canonicalJSON(files: [DesiredFile], actions: [InstallAction]) -> String {
        let fileObjects = files.sorted { $0.path < $1.path }.map { file in
            object([
                ("content_sha256", string(file.contentSHA256)),
                ("gid", "\(file.gid)"),
                ("mode", string(file.octalMode)),
                ("path", string(file.path)),
                ("uid", "\(file.uid)"),
            ])
        }
        let actionObjects = actions.map { action in
            var fields: [(String, String)] = [("kind", string(action.kind.rawValue))]
            if let label = action.label { fields.append(("label", string(label))) }
            if let path = action.path { fields.append(("path", string(path))) }
            // System-domain actions omit the domain so historical plan hashes
            // stay stable; only gui/<uid> agent actions carry it.
            if let domain = action.domain { fields.append(("domain", string(domain))) }
            return object(fields)
        }
        return object([
            ("actions", array(actionObjects)),
            ("files", array(fileObjects)),
        ])
    }

    private static func string(_ value: String) -> String {
        let escaped =
            value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func object(_ fields: [(String, String)]) -> String {
        let body = fields.sorted { $0.0 < $1.0 }.map { "\"\($0.0)\":\($0.1)" }.joined(
            separator: ",")
        return "{\(body)}"
    }

    private static func array(_ values: [String]) -> String {
        "[\(values.joined(separator: ","))]"
    }
}

enum LaunchdPlist {
    static func roostd(layout: MachineLayout) -> String {
        plist(
            label: MachineLayout.roostdLabel,
            arguments: [layout.daemonBinaryURL.path, "run"],
            keepAlive: true,
            runAtLoad: true,
            startInterval: nil
        )
    }

    static func failsafe(layout: MachineLayout) -> String {
        plist(
            label: MachineLayout.failsafeLabel,
            arguments: [layout.daemonBinaryURL.path, "failsafe"],
            keepAlive: false,
            runAtLoad: true,
            startInterval: 60
        )
    }

    /// The owner's LaunchAgent: runs the menu-bar app at login, Aqua only.
    static func agent(executablePath: String) -> String {
        let args = "\t\t<string>\(xml(executablePath))</string>"
        let entries: [(String, String)] = [
            (
                "KeepAlive",
                "<dict>\n\t\t<key>SuccessfulExit</key>\n\t\t<false/>\n\t</dict>"
            ),
            ("Label", "<string>\(xml(MachineLayout.appLabel))</string>"),
            ("LimitLoadToSessionType", "<string>Aqua</string>"),
            (
                "ProcessType", "<string>Interactive</string>"
            ),
            ("ProgramArguments", "<array>\n\(args)\n\t</array>"),
            ("RunAtLoad", "<true/>"),
        ]
        let body = entries.sorted { $0.0 < $1.0 }.map { key, value in
            "\t<key>\(key)</key>\n\t\(value)"
        }.joined(separator: "\n")
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            \(body)
            </dict>
            </plist>

            """
    }

    private static func plist(
        label: String,
        arguments: [String],
        keepAlive: Bool,
        runAtLoad: Bool,
        startInterval: Int?
    ) -> String {
        var entries: [(String, String)] = []
        if keepAlive {
            entries.append(("KeepAlive", "<true/>"))
        }
        entries.append(("Label", "<string>\(xml(label))</string>"))
        let args = arguments.map { "\t\t<string>\(xml($0))</string>" }.joined(separator: "\n")
        entries.append(
            (
                "ProgramArguments",
                "<array>\n\(args)\n\t</array>"
            ))
        if runAtLoad {
            entries.append(("RunAtLoad", "<true/>"))
        }
        if let startInterval {
            entries.append(("StartInterval", "<integer>\(startInterval)</integer>"))
        }
        let body = entries.sorted { $0.0 < $1.0 }.map { key, value in
            "\t<key>\(key)</key>\n\t\(value)"
        }.joined(separator: "\n")
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            \(body)
            </dict>
            </plist>

            """
    }

    private static func xml(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// One file inside `Roost.app`, relative to the bundle root.
public struct AppBundleFile: Equatable, Sendable {
    /// Bundle-relative path with `/` separators, e.g. `Contents/MacOS/Roost`.
    public var relativePath: String
    public var contents: Data
    public var isExecutable: Bool

    public init(relativePath: String, contents: Data, isExecutable: Bool) {
        self.relativePath = relativePath
        self.contents = contents
        self.isExecutable = isExecutable
    }
}

public struct InstallBinaries: Equatable, Sendable {
    public var roost: Data
    public var roostd: Data
    public var appFiles: [AppBundleFile]

    public init(roost: Data, roostd: Data, appFiles: [AppBundleFile] = []) {
        self.roost = roost
        self.roostd = roostd
        self.appFiles = appFiles
    }
}
