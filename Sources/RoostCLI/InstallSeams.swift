import Foundation
import RoostCore
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

public protocol InstallFileSystem: Sendable {
    func observe(_ path: String) -> ObservedFile
    func write(_ path: String, data: Data, mode: UInt16, uid: UInt32, gid: UInt32) throws
    func remove(_ path: String) throws
    func ensureDirectory(_ path: String, mode: UInt16, uid: UInt32, gid: UInt32) throws
}

public protocol InstallLaunchctl: Sendable {
    func isLoaded(_ label: String) -> Bool
    func bootout(_ label: String) throws
    func bootstrap(label: String, plist: String) throws
    func kickstart(_ label: String) throws
    func printJob(_ label: String) throws
}

public enum UninstallEndResult: Equatable, Sendable {
    case notNeeded
    case verifiedOff
    case failsafeVerifiedOff
    case failedClear
    case foreignFlag
}

public protocol InstallSessionProbe: Sendable {
    func currentSnapshot() -> StateSnapshot?
    func recordExists() -> Bool
    func endForUninstall() -> UninstallEndResult
    func waitUntilReachable(timeout: TimeInterval) -> StateSnapshot?
}

public protocol InstallHost: Sendable {
    var euid: UInt32 { get }
    var uid: UInt32 { get }
    var sudoUID: UInt32? { get }
    var stdinIsTTY: Bool { get }
    var executablePath: String { get }
    var executableDirectory: String { get }
    func homeDirectory(forUID uid: UInt32) -> String?
    func resolveUser(_ spec: String) -> UInt32?
    func confirm(_ prompt: String) -> Bool
}

public protocol InstallPayload: Sendable {
    func load(from directory: String) throws -> InstallBinaries
}

public struct InstallEnvironment: Sendable {
    public var layout: MachineLayout
    public var fileSystem: any InstallFileSystem
    public var launchctl: any InstallLaunchctl
    public var session: any InstallSessionProbe
    public var host: any InstallHost
    public var payload: any InstallPayload

    public init(
        layout: MachineLayout,
        fileSystem: any InstallFileSystem,
        launchctl: any InstallLaunchctl,
        session: any InstallSessionProbe,
        host: any InstallHost,
        payload: any InstallPayload
    ) {
        self.layout = layout
        self.fileSystem = fileSystem
        self.launchctl = launchctl
        self.session = session
        self.host = host
        self.payload = payload
    }

    static func production(
        client: any DaemonClient,
        environment: [String: String],
        stdoutIsTTY _: Bool,
        stdinIsTTY: Bool
    ) -> InstallEnvironment {
        let layout = MachineLayout.production
        let fileSystem = POSIXInstallFileSystem()
        return InstallEnvironment(
            layout: layout,
            fileSystem: fileSystem,
            launchctl: productionLaunchctl(),
            session: SocketInstallProbe(
                client: client, layout: layout, fileSystem: fileSystem),
            host: POSIXInstallHost(environment: environment, stdinIsTTY: stdinIsTTY),
            payload: DirectoryInstallPayload()
        )
    }
}

struct POSIXInstallFileSystem: InstallFileSystem {
    func observe(_ path: String) -> ObservedFile {
        var st = stat()
        let result = path.withCString { lstat($0, &st) }
        guard result == 0 else { return .missing(path) }
        let isDirectory = (Int32(st.st_mode) & Int32(S_IFMT)) == Int32(S_IFDIR)
        let mode = UInt16(st.st_mode & 0o7777)
        let uid = UInt32(st.st_uid)
        let gid = UInt32(st.st_gid)
        if isDirectory {
            return ObservedFile(
                path: path, exists: true, mode: mode, uid: uid, gid: gid, isDirectory: true)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return ObservedFile(
                path: path, exists: true, mode: mode, uid: uid, gid: gid)
        }
        return ObservedFile(
            path: path, exists: true, sha256: SHA256.hash(data), mode: mode, uid: uid, gid: gid,
            contents: data)
    }

    func write(_ path: String, data: Data, mode: UInt16, uid: UInt32, gid: UInt32) throws {
        let url = URL(fileURLWithPath: path)
        try ensureDirectory(
            url.deletingLastPathComponent().path, mode: MachineLayout.directoryMode,
            uid: uid, gid: gid)
        let temp = url.deletingLastPathComponent().appendingPathComponent(
            ".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: temp, options: .atomic)
        try applyMode(temp.path, mode: mode)
        try applyOwner(temp.path, uid: uid, gid: gid)
        let renamed = temp.path.withCString { src in
            path.withCString { dst in rename(src, dst) }
        }
        guard renamed == 0 else {
            throw InstallFailure.io("rename \(path): \(POSIXInstallFileSystem.errnoMessage())")
        }
        try applyMode(path, mode: mode)
        try applyOwner(path, uid: uid, gid: gid)
    }

    func remove(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw InstallFailure.io("remove \(path): \(error.localizedDescription)")
        }
    }

    func ensureDirectory(_ path: String, mode: UInt16, uid: UInt32, gid: UInt32) throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path, isDirectory: true),
            withIntermediateDirectories: true)
        try applyMode(path, mode: mode)
        try applyOwner(path, uid: uid, gid: gid)
    }

    private func applyMode(_ path: String, mode: UInt16) throws {
        let result = path.withCString { chmod($0, mode_t(mode)) }
        guard result == 0 else {
            throw InstallFailure.io("chmod \(path): \(POSIXInstallFileSystem.errnoMessage())")
        }
    }

    private func applyOwner(_ path: String, uid: UInt32, gid: UInt32) throws {
        let result = path.withCString { chown($0, uid_t(uid), gid_t(gid)) }
        guard result == 0 else {
            throw InstallFailure.io("chown \(path): \(POSIXInstallFileSystem.errnoMessage())")
        }
    }

    private static func errnoMessage() -> String {
        String(cString: strerror(errno))
    }
}

struct POSIXInstallHost: InstallHost {
    var environment: [String: String]
    var stdinIsTTY: Bool

    var euid: UInt32 { UInt32(geteuid()) }
    var uid: UInt32 { UInt32(getuid()) }
    var sudoUID: UInt32? { environment["SUDO_UID"].flatMap(UInt32.init) }

    var executablePath: String {
        let argv0 = ProcessInfo.processInfo.arguments[0]
        let url = URL(fileURLWithPath: argv0)
        if FileManager.default.fileExists(atPath: url.path) {
            return url.standardizedFileURL.path
        }
        return argv0
    }

    var executableDirectory: String {
        URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
    }

    func homeDirectory(forUID uid: UInt32) -> String? {
        guard let password = getpwuid(uid) else { return nil }
        return String(cString: password.pointee.pw_dir)
    }

    func resolveUser(_ spec: String) -> UInt32? {
        if let value = UInt32(spec) { return value }
        guard let password = getpwnam(spec) else { return nil }
        return UInt32(password.pointee.pw_uid)
    }

    func confirm(_ prompt: String) -> Bool {
        FileHandle.standardError.write(Data("\(prompt) ".utf8))
        guard let line = readLine() else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "y" || trimmed == "yes"
    }
}

struct DirectoryInstallPayload: InstallPayload {
    func load(from directory: String) throws -> InstallBinaries {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        let roost = dir.appendingPathComponent("roost")
        let roostd = dir.appendingPathComponent("roostd")
        guard FileManager.default.isReadableFile(atPath: roost.path),
            FileManager.default.isReadableFile(atPath: roostd.path)
        else {
            throw InstallFailure.missingBinaries(directory)
        }
        return InstallBinaries(
            roost: try Data(contentsOf: roost),
            roostd: try Data(contentsOf: roostd)
        )
    }
}

struct SocketInstallProbe: InstallSessionProbe {
    var client: any DaemonClient
    var layout: MachineLayout
    var fileSystem: any InstallFileSystem
    var processRunner: @Sendable ([String]) -> Int32

    init(
        client: any DaemonClient,
        layout: MachineLayout,
        fileSystem: any InstallFileSystem,
        processRunner: @escaping @Sendable ([String]) -> Int32 = SocketInstallProbe.runProcess
    ) {
        self.client = client
        self.layout = layout
        self.fileSystem = fileSystem
        self.processRunner = processRunner
    }

    func currentSnapshot() -> StateSnapshot? {
        do {
            return try client.send(Request(operation: .status)).state
        } catch {
            return nil
        }
    }

    func recordExists() -> Bool {
        fileSystem.observe(layout.recordURL.path).exists
    }

    func endForUninstall() -> UninstallEndResult {
        if let snapshot = currentSnapshot() {
            if snapshot.problem?.code == "foreign_flag" { return .foreignFlag }
            if !snapshot.active && snapshot.problem?.code != "clear_failed" {
                if !recordExists() { return .notNeeded }
            }
            do {
                let response = try client.send(
                    Request(operation: .off, sleep: .never, reason: "uninstall"))
                return interpret(response.state, failsafe: false)
            } catch CLIClientError.notRunning {
                return runFailsafe()
            } catch {
                return runFailsafe()
            }
        }
        if recordExists() {
            return runFailsafe()
        }
        return .notNeeded
    }

    func waitUntilReachable(timeout: TimeInterval) -> StateSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let snapshot = currentSnapshot(), snapshot.daemon.reachable {
                return snapshot
            }
            if Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.1)
        } while true
        return currentSnapshot()
    }

    private func runFailsafe() -> UninstallEndResult {
        let binary = layout.daemonBinaryURL.path
        let status = processRunner([binary, "failsafe", "--force", "--reason", "uninstall"])
        if status == 0 { return .failsafeVerifiedOff }
        if let snapshot = currentSnapshot() {
            return interpret(snapshot, failsafe: true)
        }
        return .failedClear
    }

    private func interpret(_ snapshot: StateSnapshot, failsafe: Bool) -> UninstallEndResult {
        if snapshot.problem?.code == "foreign_flag" { return .foreignFlag }
        if snapshot.problem?.code == "clear_failed" { return .failedClear }
        if !snapshot.active {
            return failsafe ? .failsafeVerifiedOff : .verifiedOff
        }
        return .failedClear
    }

    static func runProcess(_ argv: [String]) -> Int32 {
        guard let launchPath = argv.first else { return 2 }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = Array(argv.dropFirst())
        process.environment = [:]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return 1
        }
    }
}

#if os(macOS)
    struct DarwinLaunchctl: InstallLaunchctl {
        func isLoaded(_ label: String) -> Bool {
            (try? printJob(label)) != nil
        }

        func bootout(_ label: String) throws {
            _ = try run(["/bin/launchctl", "bootout", "system/\(label)"])
        }

        func bootstrap(label _: String, plist: String) throws {
            _ = try run(["/bin/launchctl", "bootstrap", "system", plist])
        }

        func kickstart(_ label: String) throws {
            _ = try run(["/bin/launchctl", "kickstart", "-k", "system/\(label)"])
        }

        func printJob(_ label: String) throws {
            _ = try run(["/bin/launchctl", "print", "system/\(label)"])
        }

        private func run(_ argv: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: argv[0])
            process.arguments = Array(argv.dropFirst())
            process.environment = ["PATH": "/bin:/usr/bin"]
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            try process.run()
            process.waitUntilExit()
            let status = process.terminationStatus
            if status != 0 {
                let message =
                    String(
                        data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8
                    ) ?? ""
                throw InstallFailure.io("\(argv.joined(separator: " ")): \(message)")
            }
            return status
        }
    }
#endif

struct UnavailableLaunchctl: InstallLaunchctl {
    func isLoaded(_ label: String) -> Bool {
        _ = label
        return false
    }

    func bootout(_ label: String) throws {
        throw InstallFailure.io("launchctl bootout \(label) is only available on macOS")
    }

    func bootstrap(label: String, plist: String) throws {
        throw InstallFailure.io(
            "launchctl bootstrap \(label) \(plist) is only available on macOS")
    }

    func kickstart(_ label: String) throws {
        throw InstallFailure.io("launchctl kickstart \(label) is only available on macOS")
    }

    func printJob(_ label: String) throws {
        throw InstallFailure.io("launchctl print \(label) is only available on macOS")
    }
}

private func productionLaunchctl() -> any InstallLaunchctl {
    #if os(macOS)
        DarwinLaunchctl()
    #else
        UnavailableLaunchctl()
    #endif
}

enum InstallFailure: Error, Equatable {
    case missingBinaries(String)
    case unresolvedOwner
    case ownerNotFound(String)
    case activeSession
    case hashMismatch(expected: String, actual: String)
    case needsConfirmation
    case clearFailed
    case verifyFailed(String)
    case io(String)
}
