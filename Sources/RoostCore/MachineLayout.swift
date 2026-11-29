import Foundation

/// Filesystem and launchd layout. Production uses `/`; tests inject a temp root.
public struct MachineLayout: Equatable, Sendable {
    public static let roostdLabel = "com.bbugyi.roostd"
    public static let failsafeLabel = "com.bbugyi.roost-failsafe"
    public static let appLabel = "com.bbugyi.roost"

    public static let production = MachineLayout(
        root: URL(fileURLWithPath: "/", isDirectory: true))

    public var root: URL

    public init(root: URL) {
        self.root = root
    }

    public init(rootPath: String) {
        self.root = URL(fileURLWithPath: rootPath, isDirectory: true)
    }

    public var dbDirectoryURL: URL {
        join("var", "db", "roost", isDirectory: true)
    }

    public var runDirectoryURL: URL {
        join("var", "run", "roost", isDirectory: true)
    }

    public var policyDirectoryURL: URL {
        join("Library", "Application Support", "Roost", isDirectory: true)
    }

    public var recordURL: URL {
        dbDirectoryURL.appendingPathComponent("session.json", isDirectory: false)
    }

    public var heartbeatURL: URL {
        dbDirectoryURL.appendingPathComponent("heartbeat", isDirectory: false)
    }

    public var logURL: URL {
        dbDirectoryURL.appendingPathComponent("log.jsonl", isDirectory: false)
    }

    public var rotatedLogURL: URL {
        dbDirectoryURL.appendingPathComponent("log.jsonl.1", isDirectory: false)
    }

    public var lockURL: URL {
        dbDirectoryURL.appendingPathComponent("lock", isDirectory: false)
    }

    public var statusURL: URL {
        runDirectoryURL.appendingPathComponent("status", isDirectory: false)
    }

    public var failsafeStampURL: URL {
        runDirectoryURL.appendingPathComponent("failsafe", isDirectory: false)
    }

    public var socketURL: URL {
        runDirectoryURL.appendingPathComponent("roostd.sock", isDirectory: false)
    }

    public var policyURL: URL {
        policyDirectoryURL.appendingPathComponent("policy.json", isDirectory: false)
    }

    public var cliBinaryURL: URL {
        join("usr", "local", "bin", "roost", isDirectory: false)
    }

    public var daemonBinaryURL: URL {
        join("usr", "local", "libexec", "roost", "roostd", isDirectory: false)
    }

    public var roostdPlistURL: URL {
        join("Library", "LaunchDaemons", "\(Self.roostdLabel).plist", isDirectory: false)
    }

    public var failsafePlistURL: URL {
        join("Library", "LaunchDaemons", "\(Self.failsafeLabel).plist", isDirectory: false)
    }

    public var appURL: URL {
        join("Applications", "Roost.app", isDirectory: true)
    }

    public var appStagingURL: URL {
        join("Applications", ".Roost.app.new", isDirectory: true)
    }

    public var appBackupURL: URL {
        join("Applications", ".Roost.app.old", isDirectory: true)
    }

    public var appExecutablePath: String {
        appURL.appendingPathComponent("Contents").appendingPathComponent("MacOS")
            .appendingPathComponent("Roost", isDirectory: false).path
    }

    /// The owner's LaunchAgent plist. Takes the owner's home directory because
    /// `~owner` lives outside the install root tests override.
    public func agentPlistPath(homeDirectory: String) -> String {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(Self.appLabel).plist", isDirectory: false).path
    }

    public func agentPlistDirectory(homeDirectory: String) -> String {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true).path
    }

    public static func guiDomain(uid: UInt32) -> String {
        "gui/\(uid)"
    }

    public static let rootUID: UInt32 = 0
    public static let wheelGID: UInt32 = 0

    public static let recordMode: UInt16 = 0o644
    public static let heartbeatMode: UInt16 = 0o644
    public static let logMode: UInt16 = 0o644
    public static let lockMode: UInt16 = 0o600
    public static let statusMode: UInt16 = 0o644
    public static let failsafeStampMode: UInt16 = 0o644
    public static let policyMode: UInt16 = 0o644
    public static let directoryMode: UInt16 = 0o755
    public static let socketMode: UInt16 = 0o666
    public static let binaryMode: UInt16 = 0o755
    public static let plistMode: UInt16 = 0o644

    private func join(_ components: String..., isDirectory: Bool) -> URL {
        var url = root
        for (index, component) in components.enumerated() {
            let last = index == components.count - 1
            url.appendPathComponent(component, isDirectory: last ? isDirectory : true)
        }
        return url
    }
}
