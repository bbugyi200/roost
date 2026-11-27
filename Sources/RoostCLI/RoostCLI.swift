import ArgumentParser
import Foundation
import RoostCore
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

public struct CLIResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct CLIInvocation: Sendable {
    public var arguments: [String]
    public var environment: [String: String]
    public var now: Date
    public var locale: Locale
    public var timeZone: TimeZone
    public var stdoutIsTTY: Bool
    public var terminalWidth: Int?
    public var client: (any DaemonClient)?
    public var config: Config?
    public var configPath: String?
    public var configExists: Bool?

    public init(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        stdoutIsTTY: Bool = ThemePolicy.stdoutIsTTY(),
        terminalWidth: Int? = nil,
        client: (any DaemonClient)? = nil,
        config: Config? = nil,
        configPath: String? = nil,
        configExists: Bool? = nil
    ) {
        self.arguments = arguments
        self.environment = environment
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
        self.stdoutIsTTY = stdoutIsTTY
        self.terminalWidth = terminalWidth
        self.client = client
        self.config = config
        self.configPath = configPath
        self.configExists = configExists
    }
}

struct CLIContext: Sendable {
    var environment: [String: String]
    var now: Date
    var locale: Locale
    var timeZone: TimeZone
    var stdoutIsTTY: Bool
    var terminalWidth: Int?
    var client: any DaemonClient
    var config: Config
    var configPath: String
    var configExists: Bool
    var socketPath: String
}

/// ArgumentParser command tree, renderers, and the install planner.
public enum RoostCLI {
    public static let version = "0.1.0"

    /// Entry point for the `roost` executable.
    public static func run() {
        let result = execute(
            CLIInvocation(arguments: Array(CommandLine.arguments.dropFirst())))
        if !result.stdout.isEmpty {
            FileHandle.standardOutput.write(Data(result.stdout.utf8))
        }
        if !result.stderr.isEmpty {
            FileHandle.standardError.write(Data(result.stderr.utf8))
        }
        if result.exitCode != 0 {
            Foundation.exit(result.exitCode)
        }
    }

    public static func execute(_ invocation: CLIInvocation) -> CLIResult {
        do {
            let context = try makeContext(invocation)
            let parsed = try Root.parseAsRoot(invocation.arguments)
            guard let action = parsed as? any RoostAction else {
                return CLIResult(
                    exitCode: 2, stdout: "", stderr: "roost: unhandled command\n")
            }
            return action.perform(context)
        } catch {
            return parseFailure(error)
        }
    }

    private static func makeContext(_ invocation: CLIInvocation) throws -> CLIContext {
        let loaded: (config: Config, path: String, exists: Bool)
        if let config = invocation.config {
            loaded = (
                config,
                invocation.configPath ?? Config.defaultPath(environment: invocation.environment),
                invocation.configExists ?? true
            )
        } else {
            loaded = try Config.load(environment: invocation.environment)
        }
        let socketPath = SocketPaths.client(environment: invocation.environment)
        let client = invocation.client ?? SocketDaemonClient(path: socketPath)
        return CLIContext(
            environment: invocation.environment,
            now: invocation.now,
            locale: invocation.locale,
            timeZone: invocation.timeZone,
            stdoutIsTTY: invocation.stdoutIsTTY,
            terminalWidth: invocation.terminalWidth,
            client: client,
            config: loaded.config,
            configPath: loaded.path,
            configExists: loaded.exists,
            socketPath: socketPath
        )
    }

    private static func parseFailure(_ error: Error) -> CLIResult {
        let code = Root.exitCode(for: error)
        var message = Root.fullMessage(for: error)
        if !message.hasSuffix("\n") { message.append("\n") }
        if code.rawValue == 0 {
            return CLIResult(exitCode: 0, stdout: message, stderr: "")
        }
        // ArgumentParser uses 2 (validationFailure) or 64 (EX_USAGE) for usage errors.
        let exit = (code.rawValue == 64 || code.rawValue == 2) ? Int32(2) : Int32(code.rawValue)
        return CLIResult(exitCode: exit, stdout: "", stderr: message)
    }
}
