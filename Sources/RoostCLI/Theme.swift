import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

public enum ColorWhen: String, Sendable, CaseIterable {
    case auto
    case always
    case never
}

public struct Theme: Equatable, Sendable {
    public var ascii: Bool
    public var color: Bool
    public var width: Int

    public init(ascii: Bool, color: Bool, width: Int) {
        self.ascii = ascii
        self.color = color
        self.width = min(max(width, 60), 120)
    }

    public var on: String { ascii ? "*" : "●" }
    public var off: String { ascii ? "-" : "○" }
    public var ok: String { ascii ? "ok" : "✓" }
    public var warning: String { ascii ? "!!" : "⚠" }
    public var fail: String { ascii ? "xx" : "✗" }
    public var arrow: String { ascii ? "->" : "→" }
    public var separator: String { ascii ? " - " : " · " }
    public var approx: String { ascii ? "~" : "≈" }
    public var rangeDash: String { ascii ? "-" : "–" }

    public enum Role: Sendable {
        case on
        case ending
        case problem
        case dim
    }

    public func paint(_ text: String, _ role: Role) -> String {
        guard color else { return text }
        return "\(role.ansi)\(text)\(Role.reset)"
    }

    public func line(_ glyph: String, _ text: String, role: Role? = nil) -> String {
        let painted = role.map { paint(glyph, $0) } ?? glyph
        return " \(painted) \(text)"
    }

    public func labeled(_ label: String, _ value: String) -> String {
        let padded = label.padding(toLength: 8, withPad: " ", startingAt: 0)
        return "   \(padded) \(value)"
    }

    public func hint(_ command: String) -> String {
        "   \(arrow) \(command)"
    }

    public func progressBar(fraction: Double) -> String {
        let cells = barWidth
        let clamped = min(max(fraction, 0), 1)
        if ascii {
            let filled = Int((clamped * Double(cells)).rounded())
            return String(repeating: "#", count: filled)
                + String(repeating: "-", count: max(cells - filled, 0))
        }
        let eighths = Int((clamped * Double(cells) * 8).rounded(.down))
        let partial: [Character] = [" ", "▏", "▎", "▍", "▌", "▋", "▊", "▉", "█"]
        return String(
            (0..<cells).map { index in
                let remaining = eighths - index * 8
                if remaining >= 8 { return Character("█") }
                if remaining <= 0 { return Character("░") }
                return partial[remaining]
            })
    }

    private var barWidth: Int {
        switch width {
        case ..<70: 12
        case ..<100: 20
        default: 32
        }
    }
}

extension Theme.Role {
    fileprivate var ansi: String {
        switch self {
        case .on: "\u{001B}[32m"
        case .ending: "\u{001B}[33m"
        case .problem: "\u{001B}[31m"
        case .dim: "\u{001B}[2m"
        }
    }

    fileprivate static let reset = "\u{001B}[0m"
}

public enum ThemePolicy {
    public static func resolve(
        asciiFlag: Bool,
        color: ColorWhen,
        environment: [String: String],
        stdoutIsTTY: Bool,
        width: Int?
    ) -> Theme {
        let ascii = asciiFlag || wantsASCII(environment: environment)
        let useColor = shouldColor(color, environment: environment, stdoutIsTTY: stdoutIsTTY)
        let columns = width ?? environment["COLUMNS"].flatMap(Int.init) ?? 80
        return Theme(ascii: ascii, color: useColor, width: columns)
    }

    public static func stdoutIsTTY() -> Bool {
        isatty(FileHandle.standardOutput.fileDescriptor) == 1
    }

    public static func stdinIsTTY() -> Bool {
        isatty(FileHandle.standardInput.fileDescriptor) == 1
    }

    private static func wantsASCII(environment: [String: String]) -> Bool {
        if environment["TERM"] == "dumb" { return true }
        let locale =
            environment["LC_ALL"] ?? environment["LC_CTYPE"] ?? environment["LANG"] ?? ""
        if locale.isEmpty { return false }
        let normalized = locale.replacingOccurrences(of: "-", with: "").uppercased()
        return !normalized.contains("UTF8")
    }

    private static func shouldColor(
        _ when: ColorWhen, environment: [String: String], stdoutIsTTY: Bool
    ) -> Bool {
        switch when {
        case .never: return false
        case .always: return true
        case .auto:
            if environment["NO_COLOR"] != nil { return false }
            if environment["CLICOLOR_FORCE"] == "1" { return true }
            return stdoutIsTTY
        }
    }
}
