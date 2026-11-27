import Foundation

public enum ConfigValueSource: String, Equatable, Sendable {
    case builtIn
    case file
    case flag

    public var displayName: String {
        switch self {
        case .builtIn: "built-in"
        case .file: "file"
        case .flag: "flag"
        }
    }
}

public struct Config: Equatable, Sendable {
    public var defaultDuration: String
    public var defaultFloor: Int
    public var maxDuration: String
    public var minFloor: Int
    public var warnBefore: String
    public var warnFloorGap: Int
    public var thermalStop: ThermalState
    public var maxBatteryTemperatureC: Double
    public var lidCloseSound: Bool
    public var hooks: Hooks
    public var sources: [String: ConfigValueSource]

    public struct Hooks: Equatable, Sendable {
        public var onStart: String
        public var onWarn: String
        public var onStop: String

        public init(onStart: String = "", onWarn: String = "", onStop: String = "") {
            self.onStart = onStart
            self.onWarn = onWarn
            self.onStop = onStop
        }
    }

    public init(
        defaultDuration: String = "2h",
        defaultFloor: Int = 20,
        maxDuration: String = "8h",
        minFloor: Int = 10,
        warnBefore: String = "10m",
        warnFloorGap: Int = 5,
        thermalStop: ThermalState = .serious,
        maxBatteryTemperatureC: Double = 42,
        lidCloseSound: Bool = true,
        hooks: Hooks = Hooks(),
        sources: [String: ConfigValueSource] = [:]
    ) {
        self.defaultDuration = defaultDuration
        self.defaultFloor = defaultFloor
        self.maxDuration = maxDuration
        self.minFloor = minFloor
        self.warnBefore = warnBefore
        self.warnFloorGap = warnFloorGap
        self.thermalStop = thermalStop
        self.maxBatteryTemperatureC = maxBatteryTemperatureC
        self.lidCloseSound = lidCloseSound
        self.hooks = hooks
        self.sources = sources
    }

    public static func defaultPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) -> String {
        if let override = environment["ROOST_CONFIG"], !override.isEmpty { return override }
        return URL(fileURLWithPath: homeDirectory)
            .appendingPathComponent(".config/roost/config.toml")
            .path
    }

    public func source(for key: String) -> ConfigValueSource {
        sources[key] ?? .builtIn
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) throws -> (config: Config, path: String, exists: Bool) {
        let path = defaultPath(environment: environment, homeDirectory: homeDirectory)
        guard fileManager.fileExists(atPath: path) else {
            return (Config(), path, false)
        }
        let contents = try String(contentsOfFile: path, encoding: .utf8)
        return (try parse(contents, file: path), path, true)
    }

    public static func parse(_ contents: String, file: String = "<config>") throws -> Config {
        var config = Config()
        var section = ""
        var sawHooks = false
        var seenKeys = Set<String>()

        for (offset, rawLine) in contents.components(separatedBy: .newlines).enumerated() {
            let lineNumber = offset + 1
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                guard line == "[hooks]", !sawHooks else {
                    throw ConfigError(
                        file: file, line: lineNumber, message: "unknown or repeated section \(line)"
                    )
                }
                section = "hooks"
                sawHooks = true
                continue
            }
            guard let separator = line.firstIndex(of: "=") else {
                throw ConfigError(file: file, line: lineNumber, message: "expected key = value")
            }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let literal = String(line[line.index(after: separator)...]).trimmingCharacters(
                in: .whitespaces)
            guard !key.isEmpty else {
                throw ConfigError(file: file, line: lineNumber, message: "empty key")
            }
            let fullKey = section.isEmpty ? key : "hooks.\(key)"
            guard seenKeys.insert(fullKey).inserted else {
                throw ConfigError(
                    file: file, line: lineNumber, message: "duplicate key `\(fullKey)`")
            }
            let value = try parseScalar(literal, file: file, line: lineNumber)
            do {
                try config.apply(value, to: fullKey)
            } catch let error as ConfigError {
                throw ConfigError(file: file, line: lineNumber, message: error.message)
            }
            config.sources[fullKey] = .file
        }
        for (key, value) in [
            ("default_duration", config.defaultDuration),
            ("max_duration", config.maxDuration),
            ("warn_before", config.warnBefore),
        ] {
            do {
                _ = try DurationParser.parse(value)
            } catch {
                let sourceLine =
                    contents.components(separatedBy: .newlines).firstIndex { line in
                        line.trimmingCharacters(in: .whitespaces).hasPrefix("\(key) =")
                            || line.trimmingCharacters(in: .whitespaces).hasPrefix("\(key)=")
                    }.map { $0 + 1 } ?? 1
                throw ConfigError(
                    file: file, line: sourceLine, message: "`\(key)` is not a valid duration")
            }
        }
        return config
    }

    public var policy: Policy {
        let maximum = (try? DurationParser.parse(maxDuration)) ?? Policy.hardMaximumDuration
        let warning = (try? DurationParser.parse(warnBefore)) ?? 10 * 60
        return Policy(
            maxDuration: maximum,
            minFloor: minFloor,
            warnBefore: warning,
            warnFloorGap: warnFloorGap,
            maxBatteryTemperatureC: maxBatteryTemperatureC,
            thermalStop: thermalStop
        ).clamped()
    }

    public func sessionSettings(
        overrides: SessionOverrides = SessionOverrides(),
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> SessionSettings {
        let durationText = overrides.duration ?? defaultDuration
        let duration = try DurationParser.parse(durationText, now: now, calendar: calendar)
        return SessionSettings(
            duration: duration,
            floorPercent: overrides.floorPercent ?? defaultFloor,
            durationSource: overrides.duration == nil
                ? (sources["default_duration"] ?? .builtIn) : .flag,
            floorSource: overrides.floorPercent == nil
                ? (sources["default_floor"] ?? .builtIn) : .flag
        )
    }

    private mutating func apply(_ value: TOMLScalar, to key: String) throws {
        switch key {
        case "default_duration": defaultDuration = try value.string(for: key)
        case "default_floor": defaultFloor = try value.integer(for: key)
        case "max_duration": maxDuration = try value.string(for: key)
        case "min_floor": minFloor = try value.integer(for: key)
        case "warn_before": warnBefore = try value.string(for: key)
        case "warn_floor_gap": warnFloorGap = try value.integer(for: key)
        case "thermal_stop":
            let text = try value.string(for: key)
            guard let parsed = ThermalState(rawValue: text), [.serious, .critical].contains(parsed)
            else {
                throw ConfigError(
                    file: "", line: 0, message: "thermal_stop must be `serious` or `critical`")
            }
            thermalStop = parsed
        case "max_battery_temp_c": maxBatteryTemperatureC = try value.number(for: key)
        case "lid_close_sound": lidCloseSound = try value.boolean(for: key)
        case "hooks.on_start": hooks.onStart = try value.string(for: key)
        case "hooks.on_warn": hooks.onWarn = try value.string(for: key)
        case "hooks.on_stop": hooks.onStop = try value.string(for: key)
        default: throw ConfigError(file: "", line: 0, message: "unknown key `\(key)`")
        }
    }

    private static func parseScalar(_ text: String, file: String, line: Int) throws -> TOMLScalar {
        if text.hasPrefix("\"") {
            guard let data = text.data(using: .utf8),
                let value = try? JSONDecoder().decode(String.self, from: data)
            else {
                throw ConfigError(file: file, line: line, message: "invalid quoted string")
            }
            return .string(value)
        }
        if text == "true" { return .boolean(true) }
        if text == "false" { return .boolean(false) }
        if let integer = Int(text) { return .integer(integer) }
        if let double = Double(text), double.isFinite { return .number(double) }
        throw ConfigError(
            file: file, line: line, message: "expected a string, integer, float, or boolean scalar")
    }

    private static func stripComment(_ line: String) -> String {
        var quoted = false
        var escaped = false
        for index in line.indices {
            let character = line[index]
            if escaped {
                escaped = false
                continue
            }
            if character == "\\", quoted {
                escaped = true
                continue
            }
            if character == "\"" { quoted.toggle() }
            if character == "#", !quoted { return String(line[..<index]) }
        }
        return line
    }
}

public struct SessionOverrides: Equatable, Sendable {
    public var duration: String?
    public var floorPercent: Int?

    public init(duration: String? = nil, floorPercent: Int? = nil) {
        self.duration = duration
        self.floorPercent = floorPercent
    }
}

public struct SessionSettings: Equatable, Sendable {
    public var duration: TimeInterval
    public var floorPercent: Int
    public var durationSource: ConfigValueSource
    public var floorSource: ConfigValueSource
}

public struct ConfigError: Error, Equatable, CustomStringConvertible {
    public let file: String
    public let line: Int
    public let message: String

    public init(file: String, line: Int, message: String) {
        self.file = file
        self.line = line
        self.message = message
    }

    public var description: String {
        line > 0 ? "\(file):\(line): \(message)" : "\(file): \(message)"
    }
}

private enum TOMLScalar {
    case string(String)
    case integer(Int)
    case number(Double)
    case boolean(Bool)

    func string(for key: String) throws -> String {
        guard case .string(let value) = self else { throw wrongType(key, "string") }
        return value
    }

    func integer(for key: String) throws -> Int {
        guard case .integer(let value) = self else { throw wrongType(key, "integer") }
        return value
    }

    func number(for key: String) throws -> Double {
        switch self {
        case .integer(let value): Double(value)
        case .number(let value): value
        default: throw wrongType(key, "number")
        }
    }

    func boolean(for key: String) throws -> Bool {
        guard case .boolean(let value) = self else { throw wrongType(key, "boolean") }
        return value
    }

    private func wrongType(_ key: String, _ expected: String) -> ConfigError {
        ConfigError(file: "", line: 0, message: "`\(key)` must be a \(expected)")
    }
}
