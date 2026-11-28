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
}

public struct InstallAction: Equatable, Sendable {
    public var kind: InstallActionKind
    public var path: String?
    public var label: String?

    public init(kind: InstallActionKind, path: String? = nil, label: String? = nil) {
        self.kind = kind
        self.path = path
        self.label = label
    }

    public static func write(_ path: String) -> InstallAction {
        InstallAction(kind: .write, path: path)
    }

    public static func remove(_ path: String) -> InstallAction {
        InstallAction(kind: .remove, path: path)
    }

    public static func bootout(_ label: String) -> InstallAction {
        InstallAction(kind: .bootout, label: label)
    }

    public static func bootstrap(label: String, plist: String) -> InstallAction {
        InstallAction(kind: .bootstrap, path: plist, label: label)
    }

    public static func kickstart(_ label: String) -> InstallAction {
        InstallAction(kind: .kickstart, label: label)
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

    public var converged: Bool { actions.isEmpty }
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

    static func plan(
        kind: InstallKind,
        desired: [DesiredFile],
        observed: [String: ObservedFile],
        loaded: Set<String>,
        layout: MachineLayout,
        ownerUID: UInt32,
        policy: PolicyFile,
        fromDirectory: String
    ) -> InstallPlan {
        let jobs = jobs(layout: layout)
        let actions: [InstallAction]
        let files: [DesiredFile]
        switch kind {
        case .install:
            files = desired
            actions = installActions(
                desired: desired, observed: observed, loaded: loaded, jobs: jobs)
        case .uninstall:
            files = []
            actions = uninstallActions(
                observed: observed, loaded: loaded, jobs: jobs, layout: layout)
        }
        let observedPolicy: PolicyFile? = observed[layout.policyURL.path].flatMap { file in
            guard file.exists, let data = file.contents else { return nil }
            return try? JSONDecoder().decode(PolicyFile.self, from: data)
        }
        return InstallPlan(
            kind: kind,
            files: files,
            actions: actions,
            hash: PlanHash.compute(files: files, actions: actions),
            ownerUID: ownerUID,
            policy: policy,
            observedPolicy: observedPolicy,
            fromDirectory: fromDirectory
        )
    }

    static func needsWrite(_ desired: DesiredFile, observed: ObservedFile?) -> Bool {
        guard let observed, observed.exists else { return true }
        return observed.sha256 != desired.contentSHA256
            || observed.mode != desired.mode
            || observed.uid != desired.uid
            || observed.gid != desired.gid
    }

    private static func installActions(
        desired: [DesiredFile],
        observed: [String: ObservedFile],
        loaded: Set<String>,
        jobs: [InstallJob]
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
        var actions: [InstallAction] = []
        for job in changed {
            actions.append(.bootout(job.label))
        }
        for file in writes {
            actions.append(.write(file.path))
        }
        for job in jobs {
            let jobChanged =
                writePaths.contains(job.binaryPath) || writePaths.contains(job.plistPath)
            if jobChanged || !loaded.contains(job.label) {
                actions.append(.bootstrap(label: job.label, plist: job.plistPath))
                actions.append(.kickstart(job.label))
            }
        }
        return actions
    }

    private static func uninstallActions(
        observed: [String: ObservedFile],
        loaded: Set<String>,
        jobs: [InstallJob],
        layout: MachineLayout
    ) -> [InstallAction] {
        var actions: [InstallAction] = []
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

public struct InstallBinaries: Equatable, Sendable {
    public var roost: Data
    public var roostd: Data

    public init(roost: Data, roostd: Data) {
        self.roost = roost
        self.roostd = roostd
    }
}
