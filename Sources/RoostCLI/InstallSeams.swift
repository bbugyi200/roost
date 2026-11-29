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
    /// Every regular file under `root`, as absolute-path observations.
    func listTree(_ root: String) -> [ObservedFile]
    func move(_ from: String, to: String) throws
}

public protocol InstallLaunchctl: Sendable {
    /// `domain` is `nil` for the system domain or `gui/<uid>` for a user agent.
    func isLoaded(_ label: String, domain: String?) -> Bool
    func bootout(_ label: String, domain: String?) throws
    func bootstrap(label: String, plist: String, domain: String?) throws
    func kickstart(_ label: String, domain: String?) throws
    func printJob(_ label: String, domain: String?) throws
    /// Whether `launchctl print gui/<uid>` succeeds, so an agent can load now
    /// rather than at the next login.
    func guiDomainAvailable(uid: UInt32) -> Bool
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
    func primaryGroup(forUID uid: UInt32) -> UInt32?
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

    func listTree(_ root: String) -> [ObservedFile] {
        var entries: [ObservedFile] = []
        guard let enumerator = FileManager.default.enumerator(atPath: root) else { return [] }
        for case let relative as String in enumerator {
            let absolute =
                (root as NSString).appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: absolute, isDirectory: &isDirectory),
                !isDirectory.boolValue
            else { continue }
            // Skip symlinks: the bundle carries only regular files.
            var st = stat()
            guard absolute.withCString({ lstat($0, &st) }) == 0,
                (Int32(st.st_mode) & Int32(S_IFMT)) == Int32(S_IFREG)
            else { continue }
            let mode = UInt16(st.st_mode & 0o7777)
            let data = try? Data(contentsOf: URL(fileURLWithPath: absolute))
            entries.append(
                ObservedFile(
                    path: absolute, exists: true,
                    sha256: data.map { SHA256.hash($0) },
                    mode: mode, uid: UInt32(st.st_uid), gid: UInt32(st.st_gid),
                    contents: data))
        }
        return entries.sorted { $0.path < $1.path }
    }

    func move(_ from: String, to: String) throws {
        do {
            try FileManager.default.moveItem(
                at: URL(fileURLWithPath: from), to: URL(fileURLWithPath: to))
        } catch {
            throw InstallFailure.io("move \(from) -> \(to): \(error.localizedDescription)")
        }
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

    func primaryGroup(forUID uid: UInt32) -> UInt32? {
        guard let password = getpwuid(uid) else { return nil }
        return UInt32(password.pointee.pw_gid)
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
            roostd: try Data(contentsOf: roostd),
            appFiles: loadAppTree(dir: dir)
        )
    }

    /// Every regular file under `<dir>/Roost.app`, or `[]` when the bundle is
    /// absent. The engine refuses a missing bundle for non-root owners.
    private func loadAppTree(dir: URL) -> [AppBundleFile] {
        let app = dir.appendingPathComponent("Roost.app", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: app.path, isDirectory: &isDirectory),
            isDirectory.boolValue,
            let enumerator = FileManager.default.enumerator(atPath: app.path)
        else { return [] }
        var files: [AppBundleFile] = []
        for case let relative as String in enumerator {
            let absolute = app.appendingPathComponent(relative)
            var childIsDirectory: ObjCBool = false
            guard
                FileManager.default.fileExists(
                    atPath: absolute.path, isDirectory: &childIsDirectory),
                !childIsDirectory.boolValue,
                let data = try? Data(contentsOf: absolute)
            else { continue }
            let executable =
                FileManager.default.isExecutableFile(atPath: absolute.path)
            files.append(
                AppBundleFile(
                    relativePath: relative, contents: data, isExecutable: executable))
        }
        return files.sorted { $0.relativePath < $1.relativePath }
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
        func isLoaded(_ label: String, domain: String?) -> Bool {
            (try? printJob(label, domain: domain)) != nil
        }

        func bootout(_ label: String, domain: String?) throws {
            _ = try run(["/bin/launchctl", "bootout", target(label, domain: domain)])
        }

        func bootstrap(label _: String, plist: String, domain: String?) throws {
            if let domain {
                _ = try run(["/bin/launchctl", "bootstrap", domain, plist])
            } else {
                _ = try run(["/bin/launchctl", "bootstrap", "system", plist])
            }
        }

        func kickstart(_ label: String, domain: String?) throws {
            _ = try run(["/bin/launchctl", "kickstart", "-k", target(label, domain: domain)])
        }

        func printJob(_ label: String, domain: String?) throws {
            _ = try run(["/bin/launchctl", "print", target(label, domain: domain)])
        }

        func guiDomainAvailable(uid: UInt32) -> Bool {
            (try? run(["/bin/launchctl", "print", MachineLayout.guiDomain(uid: uid)])) != nil
        }

        private func target(_ label: String, domain: String?) -> String {
            "\(domain ?? "system")/\(label)"
        }

        /// Runs launchctl and returns its status. stdout is discarded: nothing
        /// reads it, and `launchctl print gui/<uid>` writes over 100 KB, which
        /// fills a pipe and deadlocks a parent that waits before reading.
        /// stderr is drained to EOF before the wait for the same reason.
        private func run(_ argv: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: argv[0])
            process.arguments = Array(argv.dropFirst())
            process.environment = ["PATH": "/bin:/usr/bin"]
            let stderr = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = stderr
            try process.run()
            let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let status = process.terminationStatus
            if status != 0 {
                let message = String(data: errorData, encoding: .utf8) ?? ""
                throw InstallFailure.io("\(argv.joined(separator: " ")): \(message)")
            }
            return status
        }
    }
#endif

struct UnavailableLaunchctl: InstallLaunchctl {
    func isLoaded(_ label: String, domain: String?) -> Bool {
        _ = label
        _ = domain
        return false
    }

    func bootout(_ label: String, domain: String?) throws {
        throw InstallFailure.io(
            "launchctl bootout \(domain ?? "system")/\(label) is only available on macOS")
    }

    func bootstrap(label: String, plist: String, domain: String?) throws {
        throw InstallFailure.io(
            "launchctl bootstrap \(label) \(plist) is only available on macOS")
    }

    func kickstart(_ label: String, domain: String?) throws {
        throw InstallFailure.io("launchctl kickstart \(label) is only available on macOS")
    }

    func printJob(_ label: String, domain: String?) throws {
        throw InstallFailure.io("launchctl print \(label) is only available on macOS")
    }

    func guiDomainAvailable(uid: UInt32) -> Bool {
        _ = uid
        return false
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
    case missingAppBundle(String)
    case unresolvedOwner
    case ownerNotFound(String)
    case activeSession
    case hashMismatch(expected: String, actual: String)
    case needsConfirmation
    case clearFailed
    case verifyFailed(String)
    case io(String)
}
