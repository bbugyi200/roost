import ArgumentParser
import Foundation
import RoostCore
import RoostIPC

extension ColorWhen: ExpressibleByArgument {}

protocol RoostAction {
    func perform(_ context: CLIContext) -> CLIResult
}

struct GlobalOptions: ParsableArguments {
    @Flag(name: .customLong("ascii"), help: "Use ASCII glyphs instead of Unicode.")
    var ascii = false

    @Option(
        name: .customLong("color"),
        help: ArgumentHelp("When to color output.", valueName: "when"))
    var color: ColorWhen = .auto

    @Flag(name: [.customShort("v"), .long], help: "Print request diagnostics to stderr.")
    var verbose = false
}

struct JSONOptions: ParsableArguments {
    @Flag(name: [.customShort("j"), .customLong("json")], help: "Emit JSON.")
    var json = false
}

struct Root: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "roost",
        abstract: "Keep a MacBook awake with its lid closed — on demand, bounded, and safe.",
        discussion: """
            A session, never a switch. Every session has a duration, a battery floor, \
            and a hard cap. This CLI is a stateless client of roostd.
            """,
        version: RoostCLI.version,
        subcommands: [
            CompletionCommand.self, ConfigCommand.self, DoctorCommand.self, DrillCommand.self,
            Extend.self, Install.self, LogCommand.self, Off.self, On.self, Status.self,
            Uninstall.self, Version.self,
        ],
        defaultSubcommand: Status.self
    )
}

struct Status: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show whether a session is running. This is the default command."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions

    @Flag(name: [.customShort("w"), .long], help: "Redraw as the session changes.")
    var watch = false

    func perform(_ context: CLIContext) -> CLIResult {
        if watch {
            return watchStatus(context)
        }
        return presentDaemon(
            sending: { try context.client.send(Request(operation: .status)) },
            operation: "status",
            globals: globals,
            json: jsonOptions.json,
            context: context,
            screen: Renderer.status
        )
    }

    private func watchStatus(_ context: CLIContext) -> CLIResult {
        let theme = makeTheme(globals, context)
        let render = makeRender(theme, context)
        let stderr = verboseLog(globals, context, operation: "subscribe")
        let json = jsonOptions.json
        let tty = context.stdoutIsTTY
        let accumulator = WatchAccumulator(emit: context.stdoutSink)
        do {
            try context.client.stream(Request(operation: .subscribe)) { response in
                accumulator.append(response, json: json, tty: tty, render: render)
                return !accumulator.failed
            }
        } catch CLIClientError.notRunning {
            return notRunningResult(json: jsonOptions.json, render: render, stderr: stderr)
        } catch {
            return transportResult(error, render: render, stderr: stderr)
        }
        if accumulator.failed {
            return CLIResult(
                exitCode: 1, stdout: accumulator.stdout, stderr: stderr + "roost: encoding failed\n"
            )
        }
        if accumulator.frames == 0 {
            return perform(
                replacingWatch: context)
        }
        return CLIResult(
            exitCode: accumulator.code, stdout: accumulator.stdout, stderr: stderr)
    }

    private func perform(replacingWatch context: CLIContext) -> CLIResult {
        var copy = self
        copy.watch = false
        return copy.perform(context)
    }
}

struct On: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "on",
        abstract: "Start a closed-lid awake session."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions

    @Argument(help: "How long to stay awake (90m, 2h, until 17:30). Defaults from config.")
    var when: String?

    @Option(name: [.customShort("f"), .long], help: "Battery floor percent.")
    var floor: String?

    func perform(_ context: CLIContext) -> CLIResult {
        let theme = makeTheme(globals, context)
        let render = makeRender(theme, context)
        let durationText = when ?? context.config.defaultDuration
        let duration: TimeInterval
        do {
            duration = try DurationParser.parse(
                durationText, now: context.now, calendar: render.calendar)
        } catch {
            return CLIResult(
                exitCode: 2, stdout: "",
                stderr: Renderer.usage(
                    describe(error), hint: "roost on 90m", context: render))
        }
        let floorPercent: Int
        if let floor {
            do {
                floorPercent = try FloorParser.parse(floor)
            } catch {
                return CLIResult(
                    exitCode: 2, stdout: "",
                    stderr: Renderer.usage(
                        describe(error), hint: "roost on --floor 20", context: render))
            }
        } else {
            floorPercent = context.config.defaultFloor
        }
        let request = Request(
            operation: .on,
            durationSeconds: Int(duration.rounded()),
            floorPercent: floorPercent,
            origin: Origin.wireValue(environment: context.environment)
        )
        return presentDaemon(
            sending: { try context.client.send(request) },
            operation: "on",
            globals: globals,
            json: jsonOptions.json,
            context: context,
            screen: Renderer.onStarted
        )
    }
}

struct Extend: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "extend",
        abstract: "Add time to the active session, up to the cap."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions

    @Argument(help: "Extra time to add. Defaults to 30m.")
    var duration: String = "30m"

    func perform(_ context: CLIContext) -> CLIResult {
        let theme = makeTheme(globals, context)
        let render = makeRender(theme, context)
        let amount: TimeInterval
        do {
            amount = try DurationParser.parse(
                duration, now: context.now, calendar: render.calendar)
        } catch {
            return CLIResult(
                exitCode: 2, stdout: "",
                stderr: Renderer.usage(
                    describe(error), hint: "roost extend 30m", context: render))
        }
        let request = Request(operation: .extend, extensionSeconds: Int(amount.rounded()))
        return presentDaemon(
            sending: { try context.client.send(request) },
            operation: "extend",
            globals: globals,
            json: jsonOptions.json,
            context: context,
            screen: Renderer.status
        )
    }
}

struct Off: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "off",
        abstract: "End the session and restore normal sleep."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions

    @Flag(name: .customLong("sleep"), help: "Sleep now, even if the lid is open.")
    var sleep = false

    func perform(_ context: CLIContext) -> CLIResult {
        let request = Request(operation: .off, sleep: sleep ? .now : .auto)
        return presentDaemon(
            sending: { try context.client.send(request) },
            operation: "off",
            globals: globals,
            json: jsonOptions.json,
            context: context,
            screen: Renderer.offAccepted
        )
    }
}

struct LogCommand: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "log",
        abstract: "List recent sessions, newest first."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions

    @Option(name: .shortAndLong, help: "Maximum rows to print.")
    var n: Int?

    func perform(_ context: CLIContext) -> CLIResult {
        let theme = makeTheme(globals, context)
        let render = makeRender(theme, context)
        let stderr = verboseLog(globals, context, operation: "log")
        let response: Response
        do {
            response = try context.client.send(Request(operation: .log, limit: n))
        } catch CLIClientError.notRunning {
            return notRunningResult(json: jsonOptions.json, render: render, stderr: stderr)
        } catch {
            return transportResult(error, render: render, stderr: stderr)
        }
        if jsonOptions.json {
            do {
                return CLIResult(
                    exitCode: response.state.daemon.reachable ? 0 : 1,
                    stdout: try JSONOutput.encode(LogJSON(sessions: response.log ?? [])),
                    stderr: stderr)
            } catch {
                return CLIResult(exitCode: 1, stdout: "", stderr: stderr + "roost: \(error)\n")
            }
        }
        if !response.state.daemon.reachable {
            return CLIResult(
                exitCode: 1, stdout: Renderer.notRunning(context: render), stderr: stderr)
        }
        return CLIResult(
            exitCode: 0, stdout: Renderer.log(response.log ?? [], context: render), stderr: stderr)
    }
}

struct DoctorCommand: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check the install, sleep override, reachability, notifications, and proof.",
        discussion: "Every ⚠ and ✗ line has a → fix line. Exits 1 only when a check fails."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions

    func perform(_ context: CLIContext) -> CLIResult {
        let theme = makeTheme(globals, context)
        let render = makeRender(theme, context)
        let facts = context.doctorFacts.gather(
            client: context.client, environment: context.environment, now: context.now)
        let report = Doctor.report(facts, locale: context.locale, timeZone: context.timeZone)
        if jsonOptions.json {
            do {
                return CLIResult(
                    exitCode: report.exitCode, stdout: try JSONOutput.encode(report))
            } catch {
                return CLIResult(exitCode: 1, stdout: "", stderr: "roost: \(error)\n")
            }
        }
        return CLIResult(
            exitCode: report.exitCode, stdout: Renderer.doctor(report, context: render))
    }
}

struct DrillCommand: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "drill",
        abstract: "Run the guided closed-lid test at the Mac (needs a terminal; never unattended).",
        discussion: """
            Arms a 3-minute session, asks you to close the lid, and checks that the Mac \
            held awake, ended by the timer, slept, woke on open, and showed the lock \
            screen. The result is saved to ~/.local/state/roost/drills.jsonl, which \
            roost doctor reads. Agents never run this.
            """
    )

    @OptionGroup var globals: GlobalOptions

    @Flag(
        name: [.customShort("y"), .customLong("yes")],
        help: "Refused: the drill never runs unattended.")
    var yes = false

    func perform(_ context: CLIContext) -> CLIResult {
        Drill.run(
            Drill.Options(yes: yes, ascii: globals.ascii, color: globals.color), context: context)
    }
}

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Show configuration values and their sources.",
        subcommands: [Show.self, Path.self],
        defaultSubcommand: Show.self
    )

    struct Show: ParsableCommand, RoostAction {
        static let configuration = CommandConfiguration(
            commandName: "show",
            abstract:
                "Print each value and whether it came from built-in defaults, a file, or a flag."
        )

        @OptionGroup var globals: GlobalOptions

        func perform(_ context: CLIContext) -> CLIResult {
            let theme = makeTheme(globals, context)
            let render = makeRender(theme, context)
            return CLIResult(
                exitCode: 0,
                stdout: Renderer.configShow(
                    context.config, path: context.configPath, exists: context.configExists,
                    context: render)
            )
        }
    }

    struct Path: ParsableCommand, RoostAction {
        static let configuration = CommandConfiguration(
            commandName: "path",
            abstract: "Print the configuration file path."
        )

        func perform(_ context: CLIContext) -> CLIResult {
            CLIResult(exitCode: 0, stdout: context.configPath + "\n")
        }
    }
}

struct CompletionCommand: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "completion",
        abstract: "Print a shell completion script."
    )

    enum Shell: String, ExpressibleByArgument {
        case bash
        case fish
        case zsh
    }

    @Argument(help: "Shell to generate completions for.")
    var shell: Shell

    func perform(_ context: CLIContext) -> CLIResult {
        let completionShell: CompletionShell
        switch shell {
        case .bash: completionShell = .bash
        case .fish: completionShell = .fish
        case .zsh: completionShell = .zsh
        }
        var script = Root.completionScript(for: completionShell)
        if !script.hasSuffix("\n") { script.append("\n") }
        return CLIResult(exitCode: 0, stdout: script)
    }
}

struct InstallOptions: ParsableArguments {
    @Flag(
        name: [.customShort("n"), .customLong("dry-run")],
        help: "Print the plan without applying it.")
    var dryRun = false

    @Flag(name: [.customShort("y"), .customLong("yes")], help: "Apply without prompting.")
    var yes = false

    @Option(name: .customLong("expect-plan"), help: "Refuse unless the plan hash matches.")
    var expectPlan: String?

    @Option(
        name: .customLong("from"), help: "Directory containing roost, roostd, and Roost.app.")
    var from: String?

    @Option(name: .customLong("owner"), help: "Owner user name or uid.")
    var owner: String?
}

struct Install: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install the CLI, roostd, both LaunchDaemons, Roost.app, and policy."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions
    @OptionGroup var install: InstallOptions

    func perform(_ context: CLIContext) -> CLIResult {
        Installer.run(
            InstallRequest(
                kind: .install, dryRun: install.dryRun, json: jsonOptions.json, yes: install.yes,
                expectPlan: install.expectPlan, from: install.from, owner: install.owner,
                globals: globals),
            context: context)
    }
}

struct Uninstall: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "End any session, then remove Roost.app, roostd, both LaunchDaemons, and policy."
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var jsonOptions: JSONOptions
    @OptionGroup var install: InstallOptions

    func perform(_ context: CLIContext) -> CLIResult {
        Installer.run(
            InstallRequest(
                kind: .uninstall, dryRun: install.dryRun, json: jsonOptions.json, yes: install.yes,
                expectPlan: install.expectPlan, from: install.from, owner: install.owner,
                globals: globals),
            context: context)
    }
}

struct Version: ParsableCommand, RoostAction {
    static let configuration = CommandConfiguration(
        commandName: "version",
        abstract: "Print the roost version."
    )

    @OptionGroup var jsonOptions: JSONOptions

    func perform(_ context: CLIContext) -> CLIResult {
        if jsonOptions.json {
            struct Payload: Encodable {
                var schemaVersion = 1
                var version: String
                enum CodingKeys: String, CodingKey {
                    case schemaVersion = "schema_version"
                    case version
                }
            }
            do {
                return CLIResult(
                    exitCode: 0,
                    stdout: try JSONOutput.encode(Payload(version: RoostCLI.version)))
            } catch {
                return CLIResult(exitCode: 1, stdout: "", stderr: "roost: \(error)\n")
            }
        }
        return CLIResult(exitCode: 0, stdout: "roost \(RoostCLI.version)\n")
    }
}

/// Single-threaded watch accumulator. `stream` invokes the callback on the
/// calling thread, so no locking is needed.
private final class WatchAccumulator: @unchecked Sendable {
    var stdout = ""
    var code: Int32 = 0
    var frames = 0
    var failed = false
    private var last = ""
    private let emit: (@Sendable (String) -> Void)?

    init(emit: (@Sendable (String) -> Void)? = nil) {
        self.emit = emit
    }

    func append(_ response: Response, json: Bool, tty: Bool, render: RenderContext) {
        frames += 1
        if !response.state.daemon.reachable || response.error != nil { code = 1 }
        if tty {
            let body = Renderer.status(response.state, context: render)
            if body != last {
                write(frames > 1 ? "\u{001B}[H\u{001B}[J" + body : body)
                last = body
            }
            return
        }
        let frame: String
        if json {
            guard let encoded = try? JSONOutput.encode(response.state) else {
                failed = true
                return
            }
            frame = encoded
        } else {
            let line = Renderer.compact(response.state, context: render)
            frame = line.hasSuffix("\n") ? line : line + "\n"
        }
        if frame != last {
            write(frame)
            last = frame
        }
    }

    private func write(_ text: String) {
        if let emit {
            emit(text)
        } else {
            stdout += text
        }
    }
}

func makeTheme(_ globals: GlobalOptions, _ context: CLIContext) -> Theme {
    ThemePolicy.resolve(
        asciiFlag: globals.ascii,
        color: globals.color,
        environment: context.environment,
        stdoutIsTTY: context.stdoutIsTTY,
        width: context.terminalWidth
    )
}

func makeRender(_ theme: Theme, _ context: CLIContext) -> RenderContext {
    RenderContext(
        theme: theme, locale: context.locale, timeZone: context.timeZone, config: context.config)
}

private func verboseLog(
    _ globals: GlobalOptions, _ context: CLIContext, operation: String
) -> String {
    guard globals.verbose else { return "" }
    return "roost: op=\(operation) socket=\(context.socketPath)\n"
}

private func presentDaemon(
    sending: () throws -> Response,
    operation: String,
    globals: GlobalOptions,
    json: Bool,
    context: CLIContext,
    screen: (StateSnapshot, RenderContext) -> String
) -> CLIResult {
    let theme = makeTheme(globals, context)
    let render = makeRender(theme, context)
    let stderr = verboseLog(globals, context, operation: operation)
    let response: Response
    do {
        response = try sending()
    } catch CLIClientError.notRunning {
        return notRunningResult(json: json, render: render, stderr: stderr)
    } catch {
        return transportResult(error, render: render, stderr: stderr)
    }
    if json {
        do {
            let code: Int32 = (!response.state.daemon.reachable || response.error != nil) ? 1 : 0
            return CLIResult(
                exitCode: code, stdout: try JSONOutput.encode(response.state), stderr: stderr)
        } catch {
            return CLIResult(exitCode: 1, stdout: "", stderr: stderr + "roost: \(error)\n")
        }
    }
    if let error = response.error {
        return CLIResult(
            exitCode: 1, stdout: Renderer.refusal(error, context: render), stderr: stderr)
    }
    if !response.state.daemon.reachable {
        return CLIResult(
            exitCode: 1, stdout: Renderer.notRunning(context: render), stderr: stderr)
    }
    return CLIResult(exitCode: 0, stdout: screen(response.state, render), stderr: stderr)
}

private func notRunningResult(json: Bool, render: RenderContext, stderr: String) -> CLIResult {
    if json {
        do {
            return CLIResult(
                exitCode: 1,
                stdout: try JSONOutput.encode(StateSnapshot(daemon: DaemonInfo(reachable: false))),
                stderr: stderr)
        } catch {
            return CLIResult(exitCode: 1, stdout: "", stderr: stderr + "roost: \(error)\n")
        }
    }
    return CLIResult(exitCode: 1, stdout: Renderer.notRunning(context: render), stderr: stderr)
}

private func transportResult(_ error: Error, render: RenderContext, stderr: String) -> CLIResult {
    let message: String
    if case .transport(let text) = error as? CLIClientError {
        message = text
    } else if case .emptyResponse = error as? CLIClientError {
        message = "the daemon returned no response"
    } else {
        message = String(describing: error)
    }
    return CLIResult(
        exitCode: 1, stdout: Renderer.usage(message, hint: "roost status", context: render),
        stderr: stderr)
}

private func describe(_ error: Error) -> String {
    if let parse = error as? DurationParseError { return parse.description }
    if let parse = error as? FloorParseError { return parse.description }
    return String(describing: error)
}
