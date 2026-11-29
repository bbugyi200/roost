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
    public var stdinIsTTY: Bool
    public var terminalWidth: Int?
    public var client: (any DaemonClient)?
    public var config: Config?
    public var configPath: String?
    public var configExists: Bool?
    public var installEnvironment: InstallEnvironment?
    public var stdoutSink: (@Sendable (String) -> Void)?
    public var doctorFacts: (any DoctorFactsSource)?
    public var drillTerminal: (any DrillTerminal)?
    public var drillHost: (any DrillHost)?

    public init(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        stdoutIsTTY: Bool = ThemePolicy.stdoutIsTTY(),
        stdinIsTTY: Bool = ThemePolicy.stdinIsTTY(),
        terminalWidth: Int? = nil,
        client: (any DaemonClient)? = nil,
        config: Config? = nil,
        configPath: String? = nil,
        configExists: Bool? = nil,
        installEnvironment: InstallEnvironment? = nil,
        stdoutSink: (@Sendable (String) -> Void)? = nil,
        doctorFacts: (any DoctorFactsSource)? = nil,
        drillTerminal: (any DrillTerminal)? = nil,
        drillHost: (any DrillHost)? = nil
    ) {
        self.arguments = arguments
        self.environment = environment
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
        self.stdoutIsTTY = stdoutIsTTY
        self.stdinIsTTY = stdinIsTTY
        self.terminalWidth = terminalWidth
        self.client = client
        self.config = config
        self.configPath = configPath
        self.configExists = configExists
        self.installEnvironment = installEnvironment
        self.stdoutSink = stdoutSink
        self.doctorFacts = doctorFacts
        self.drillTerminal = drillTerminal
        self.drillHost = drillHost
    }
}

struct CLIContext: Sendable {
    var environment: [String: String]
    var now: Date
    var locale: Locale
    var timeZone: TimeZone
    var stdoutIsTTY: Bool
    var stdinIsTTY: Bool
    var terminalWidth: Int?
    var client: any DaemonClient
    var config: Config
    var configPath: String
    var configExists: Bool
    var socketPath: String
    var install: InstallEnvironment
    var usesInjectedInstallConfig: Bool
    var stdoutSink: (@Sendable (String) -> Void)?
    var doctorFacts: any DoctorFactsSource
    var drillTerminal: any DrillTerminal
    var drillHost: any DrillHost
}

/// ArgumentParser command tree, renderers, and the install planner.
public enum RoostCLI {
    public static let version = RoostCore.version

    /// Entry point for the `roost` executable.
    public static func run() {
        let result = execute(
            CLIInvocation(
                arguments: Array(CommandLine.arguments.dropFirst()),
                stdoutSink: { text in
                    FileHandle.standardOutput.write(Data(text.utf8))
                }))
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
            var parsed = try Root.parseAsRoot(invocation.arguments)
            if let action = parsed as? any RoostAction {
                return action.perform(context)
            }
            try parsed.run()
            return CLIResult(exitCode: 0, stdout: "", stderr: "")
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
        let install =
            invocation.installEnvironment
            ?? InstallEnvironment.production(
                client: client,
                environment: invocation.environment,
                stdoutIsTTY: invocation.stdoutIsTTY,
                stdinIsTTY: invocation.stdinIsTTY
            )
        return CLIContext(
            environment: invocation.environment,
            now: invocation.now,
            locale: invocation.locale,
            timeZone: invocation.timeZone,
            stdoutIsTTY: invocation.stdoutIsTTY,
            stdinIsTTY: invocation.stdinIsTTY,
            terminalWidth: invocation.terminalWidth,
            client: client,
            config: loaded.config,
            configPath: loaded.path,
            configExists: loaded.exists,
            socketPath: socketPath,
            install: install,
            usesInjectedInstallConfig: invocation.config != nil,
            stdoutSink: invocation.stdoutSink,
            doctorFacts: invocation.doctorFacts ?? SystemDoctorFacts(),
            drillTerminal: invocation.drillTerminal ?? StandardDrillTerminal(),
            drillHost: invocation.drillHost ?? SystemDrillHost()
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
