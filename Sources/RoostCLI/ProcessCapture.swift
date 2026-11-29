import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Output of one bounded child process.
public struct CapturedProcess: Equatable, Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool

    public init(status: Int32, stdout: String, stderr: String, timedOut: Bool = false) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

/// Runs a fixed argv with a fixed PATH, drains stdout and stderr while it runs
/// (so a chatty child never fills a pipe), and kills it at the deadline.
public enum ProcessCapture {
    public static func run(
        _ argv: [String], timeout: TimeInterval = 5, environment: [String: String]? = nil
    ) -> CapturedProcess? {
        guard let launchPath = argv.first,
            FileManager.default.isExecutableFile(atPath: launchPath)
        else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = Array(argv.dropFirst())
        process.environment = environment ?? ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let outBuffer = DataBox()
        let errBuffer = DataBox()
        let group = DispatchGroup()
        do {
            try process.run()
        } catch {
            return nil
        }
        for (pipe, box) in [(out, outBuffer), (err, errBuffer)] {
            group.enter()
            DispatchQueue.global().async {
                box.set(pipe.fileHandleForReading.readDataToEndOfFile())
                group.leave()
            }
        }
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            process.waitUntilExit()
            finished.signal()
        }
        var timedOut = false
        if finished.wait(timeout: .now() + max(timeout, 0.1)) == .timedOut {
            timedOut = true
            kill(process.processIdentifier, SIGKILL)
            finished.wait()
        }
        _ = group.wait(timeout: .now() + 2)
        return CapturedProcess(
            status: process.terminationStatus,
            stdout: String(decoding: outBuffer.get(), as: UTF8.self),
            stderr: String(decoding: errBuffer.get(), as: UTF8.self),
            timedOut: timedOut)
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
