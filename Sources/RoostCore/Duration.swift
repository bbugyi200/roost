import Foundation

public enum DurationParseError: Error, Equatable, CustomStringConvertible {
    case empty
    case invalid(String)
    case nonPositive

    public var description: String {
        switch self {
        case .empty: "Duration is empty."
        case .invalid(let input): "Invalid duration: \(input)"
        case .nonPositive: "Duration must be greater than zero."
        }
    }
}

public enum DurationParser {
    /// Parses compact durations and local-clock `until` expressions.
    public static func parse(
        _ input: String,
        now: Date = Date(),
        calendar inputCalendar: Calendar = .current
    ) throws -> TimeInterval {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw DurationParseError.empty }
        if value.lowercased().hasPrefix("until ") {
            return try parseUntil(String(value.dropFirst(6)), now: now, calendar: inputCalendar)
        }
        return try parseUnits(value)
    }

    private static func parseUnits(_ input: String) throws -> TimeInterval {
        let pattern = #"(\d+(?:\.\d+)?)\s*(hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)"#
        let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { throw DurationParseError.invalid(input) }

        var cursor = 0
        var seconds: TimeInterval = 0
        for match in matches {
            let between = ns.substring(
                with: NSRange(location: cursor, length: match.range.location - cursor))
            guard between.allSatisfy(\.isWhitespace) else {
                throw DurationParseError.invalid(input)
            }
            let number = Double(ns.substring(with: match.range(at: 1)))!
            let unit = ns.substring(with: match.range(at: 2)).lowercased()
            let multiplier: Double
            switch unit.first {
            case "h": multiplier = 3600
            case "m": multiplier = 60
            default: multiplier = 1
            }
            seconds += number * multiplier
            cursor = NSMaxRange(match.range)
        }
        let trailing = ns.substring(from: cursor)
        guard trailing.allSatisfy(\.isWhitespace) else { throw DurationParseError.invalid(input) }
        guard seconds.isFinite, seconds > 0 else { throw DurationParseError.nonPositive }
        return seconds
    }

    private static func parseUntil(_ input: String, now: Date, calendar: Calendar) throws
        -> TimeInterval
    {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pattern = #"^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$"#
        guard let match = normalized.range(of: pattern, options: .regularExpression) else {
            throw DurationParseError.invalid("until \(input)")
        }
        let text = String(normalized[match])
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        let result = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))!
        var hour = Int(ns.substring(with: result.range(at: 1)))!
        let minute =
            result.range(at: 2).location == NSNotFound
            ? 0
            : Int(ns.substring(with: result.range(at: 2)))!
        let meridiem =
            result.range(at: 3).location == NSNotFound
            ? nil
            : ns.substring(with: result.range(at: 3))

        guard minute <= 59 else { throw DurationParseError.invalid("until \(input)") }
        if let meridiem {
            guard (1...12).contains(hour) else {
                throw DurationParseError.invalid("until \(input)")
            }
            hour %= 12
            if meridiem == "pm" { hour += 12 }
        } else {
            guard (0...23).contains(hour) else {
                throw DurationParseError.invalid("until \(input)")
            }
        }

        let localCalendar = calendar
        let today = localCalendar.dateComponents([.year, .month, .day], from: now)
        var targetComponents = DateComponents()
        targetComponents.year = today.year
        targetComponents.month = today.month
        targetComponents.day = today.day
        targetComponents.hour = hour
        targetComponents.minute = minute
        targetComponents.second = 0
        guard var target = localCalendar.date(from: targetComponents) else {
            throw DurationParseError.invalid("until \(input)")
        }
        if target <= now {
            guard let nextDay = localCalendar.date(byAdding: .day, value: 1, to: now) else {
                throw DurationParseError.invalid("until \(input)")
            }
            let nextComponents = localCalendar.dateComponents([.year, .month, .day], from: nextDay)
            targetComponents.year = nextComponents.year
            targetComponents.month = nextComponents.month
            targetComponents.day = nextComponents.day
            guard let nextTarget = localCalendar.date(from: targetComponents) else {
                throw DurationParseError.invalid("until \(input)")
            }
            target = nextTarget
        }
        return target.timeIntervalSince(now)
    }
}

public enum FloorParser {
    public static func parse(_ input: String) throws -> Int {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasSuffix("%") ? String(trimmed.dropLast()) : trimmed
        guard let value = Int(digits), (0...100).contains(value) else {
            throw FloorParseError.invalid(trimmed)
        }
        return value
    }
}

public enum FloorParseError: Error, Equatable, CustomStringConvertible {
    case invalid(String)

    public var description: String {
        switch self {
        case .invalid(let value): "Invalid battery floor: \(value)"
        }
    }
}

public enum Format {
    /// Spoken duration used in notifications and accessibility copy.
    public static func spokenDuration(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(Int(max(seconds, 0)) / 60, 1)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 { return "\(totalMinutes) minute\(totalMinutes == 1 ? "" : "s")" }
        if minutes == 0 { return "\(hours) hour\(hours == 1 ? "" : "s")" }
        return "\(hours) hour\(hours == 1 ? "" : "s") \(minutes) minute\(minutes == 1 ? "" : "s")"
    }

    public static func durationWords(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(Int(seconds.rounded(.down)) / 60, 0)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0, minutes > 0 { return "\(hours)h \(minutes)m" }
        if hours > 0 { return "\(hours)h" }
        return "\(max(totalMinutes, seconds > 0 ? 1 : 0))m"
    }

    public static func countdown(_ seconds: TimeInterval, includeSeconds: Bool = false) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        if hours > 0 {
            return includeSeconds
                ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
                : String(format: "%d:%02d", hours, minutes)
        }
        if includeSeconds { return String(format: "%d:%02d", minutes, remainder) }
        return "\(minutes)m"
    }

    public static func clock(
        _ date: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        calendar: Calendar = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.calendar = calendar
        formatter.amSymbol = "AM"
        formatter.pmSymbol = "PM"
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    /// Compact range used by `roost` status and `roost log`, for example `Tue 2:00–3:47 PM`.
    public static func sessionRange(
        started: Date,
        ended: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        calendar: Calendar = .current
    ) -> String {
        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = locale
        weekdayFormatter.timeZone = timeZone
        weekdayFormatter.calendar = calendar
        weekdayFormatter.dateFormat = "EEE"
        let start = clock(started, locale: locale, timeZone: timeZone, calendar: calendar)
        let end = clock(ended, locale: locale, timeZone: timeZone, calendar: calendar)
        let range: String
        if let startMeridiem = start.split(separator: " ").last,
            let endMeridiem = end.split(separator: " ").last,
            startMeridiem == endMeridiem,
            let startTime = start.split(separator: " ").first
        {
            range = "\(startTime)–\(end)"
        } else {
            range = "\(start)–\(end)"
        }
        return "\(weekdayFormatter.string(from: started)) \(range)"
    }

    public static func temperature(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
