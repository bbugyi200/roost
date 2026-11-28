import Foundation
import RoostCore

enum RFC3339 {
    static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func date(from string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.date(from: string)
    }
}

enum StoreJSON {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        JSONDecoder()
    }
}

/// Wire form of `StopReason`. Associated values live in `reason` copy text.
public enum ReasonCode: String, Codable, Sendable, CaseIterable {
    case deadline
    case batteryFloor = "battery_floor"
    case batteryUnreadable = "battery_unreadable"
    case thermalCritical = "thermal_critical"
    case thermalSerious = "thermal_serious"
    case batteryTooHot = "battery_too_hot"
    case stopped
    case rebooted
    case shutdown
    case logout
    case externalFlagChange = "external_flag_change"
    case flagStateUnknown = "flag_state_unknown"
    case failsafeRecovery = "failsafe_recovery"
    case uninstall

    public init(_ reason: StopReason) {
        switch reason {
        case .deadline: self = .deadline
        case .batteryFloor: self = .batteryFloor
        case .batteryUnreadable: self = .batteryUnreadable
        case .thermalCritical: self = .thermalCritical
        case .thermalSerious: self = .thermalSerious
        case .batteryTooHot: self = .batteryTooHot
        case .stopped: self = .stopped
        case .rebooted: self = .rebooted
        case .shutdown: self = .shutdown
        case .logout: self = .logout
        case .externalFlagChange: self = .externalFlagChange
        case .flagStateUnknown: self = .flagStateUnknown
        case .failsafeRecovery: self = .failsafeRecovery
        case .uninstall: self = .uninstall
        }
    }
}

extension StopReason {
    public var reasonCode: ReasonCode { ReasonCode(self) }
}

public enum SleepOutcome: String, Codable, Sendable {
    case confirmed
    case requested
    case skippedLidOpen = "skipped_lid_open"
    case skippedLidUnknown = "skipped_lid_unknown"
    case skippedDesk = "skipped_desk"
    case skippedPolicy = "skipped_policy"
    case failed
}

public struct SessionRecord: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var id: String
    public var generation: UInt64
    public var ownerUID: UInt32
    public var origin: String
    public var startedAt: String
    public var endsAt: String
    public var maxEndsAt: String
    public var startedContinuous: TimeInterval
    public var deadlineContinuous: TimeInterval
    public var maxDeadlineContinuous: TimeInterval
    public var floorPercent: Int
    public var status: SessionStatus
    public var bootID: String?
    public var deadlineWarningSent: Bool
    public var floorWarningSent: Bool
    public var reasonCode: String?
    public var reason: String?
    public var sleepPolicy: SleepPolicy?
    public var sleep: SleepOutcome?

    public init(
        schemaVersion: Int = RoostCore.schemaVersion,
        id: String,
        generation: UInt64,
        ownerUID: UInt32,
        origin: String,
        startedAt: String,
        endsAt: String,
        maxEndsAt: String,
        startedContinuous: TimeInterval,
        deadlineContinuous: TimeInterval,
        maxDeadlineContinuous: TimeInterval,
        floorPercent: Int,
        status: SessionStatus,
        bootID: String? = nil,
        deadlineWarningSent: Bool = false,
        floorWarningSent: Bool = false,
        reasonCode: String? = nil,
        reason: String? = nil,
        sleepPolicy: SleepPolicy? = nil,
        sleep: SleepOutcome? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.generation = generation
        self.ownerUID = ownerUID
        self.origin = origin
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.maxEndsAt = maxEndsAt
        self.startedContinuous = startedContinuous
        self.deadlineContinuous = deadlineContinuous
        self.maxDeadlineContinuous = maxDeadlineContinuous
        self.floorPercent = floorPercent
        self.status = status
        self.bootID = bootID
        self.deadlineWarningSent = deadlineWarningSent
        self.floorWarningSent = floorWarningSent
        self.reasonCode = reasonCode
        self.reason = reason
        self.sleepPolicy = sleepPolicy
        self.sleep = sleep
    }

    public init(
        session: Session,
        reason: StopReason? = nil,
        sleepPolicy: SleepPolicy? = nil,
        sleep: SleepOutcome? = nil
    ) {
        let maxEnds = session.startedAt.addingTimeInterval(
            session.maximumDeadlineContinuous - session.startedContinuous)
        self.init(
            id: session.id,
            generation: session.generation,
            ownerUID: session.ownerUID,
            origin: session.origin.wireValue,
            startedAt: RFC3339.string(from: session.startedAt),
            endsAt: RFC3339.string(from: session.endsAt),
            maxEndsAt: RFC3339.string(from: maxEnds),
            startedContinuous: session.startedContinuous,
            deadlineContinuous: session.deadlineContinuous,
            maxDeadlineContinuous: session.maximumDeadlineContinuous,
            floorPercent: session.floorPercent,
            status: session.status,
            bootID: session.bootID,
            deadlineWarningSent: session.deadlineWarningSent,
            floorWarningSent: session.floorWarningSent,
            reasonCode: reason.map { ReasonCode($0).rawValue },
            reason: reason.map { Copy.stopReason($0) },
            sleepPolicy: sleepPolicy,
            sleep: sleep
        )
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id
        case generation
        case ownerUID = "owner_uid"
        case origin
        case startedAt = "started_at"
        case endsAt = "ends_at"
        case maxEndsAt = "max_ends_at"
        case startedContinuous = "started_continuous"
        case deadlineContinuous = "deadline_continuous"
        case maxDeadlineContinuous = "max_deadline_continuous"
        case floorPercent = "floor_pct"
        case status
        case bootID = "boot_id"
        case deadlineWarningSent = "deadline_warning_sent"
        case floorWarningSent = "floor_warning_sent"
        case reasonCode = "reason_code"
        case reason
        case sleepPolicy = "sleep_policy"
        case sleep
    }

    public func makeSession() -> Session? {
        guard let origin = SessionOrigin(wireValue: origin),
            let startedAt = RFC3339.date(from: startedAt),
            let endsAt = RFC3339.date(from: endsAt)
        else {
            return nil
        }
        return Session(
            id: id,
            generation: generation,
            ownerUID: ownerUID,
            origin: origin,
            startedAt: startedAt,
            startedContinuous: startedContinuous,
            deadlineContinuous: deadlineContinuous,
            maximumDeadlineContinuous: maxDeadlineContinuous,
            endsAt: endsAt,
            floorPercent: floorPercent,
            status: status,
            deadlineWarningSent: deadlineWarningSent,
            floorWarningSent: floorWarningSent,
            bootID: bootID
        )
    }
}

public struct Heartbeat: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var pid: Int32
    public var bootID: String
    public var wallEpoch: TimeInterval
    public var continuous: TimeInterval
    public var generation: UInt64

    public init(
        schemaVersion: Int = RoostCore.schemaVersion,
        pid: Int32,
        bootID: String,
        wallEpoch: TimeInterval,
        continuous: TimeInterval,
        generation: UInt64
    ) {
        self.schemaVersion = schemaVersion
        self.pid = pid
        self.bootID = bootID
        self.wallEpoch = wallEpoch
        self.continuous = continuous
        self.generation = generation
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case pid
        case bootID = "boot_id"
        case wallEpoch = "wall_epoch"
        case continuous
        case generation
    }
}

public struct LogRow: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var id: String
    public var generation: UInt64
    public var origin: String
    public var startedAt: String
    public var endedAt: String
    public var floorPercent: Int
    public var bootID: String?
    public var reasonCode: String
    public var reason: String
    public var sleep: SleepOutcome
    public var wokeAt: String?

    public init(
        schemaVersion: Int = RoostCore.schemaVersion,
        id: String,
        generation: UInt64,
        origin: String,
        startedAt: String,
        endedAt: String,
        floorPercent: Int,
        bootID: String? = nil,
        reasonCode: String,
        reason: String,
        sleep: SleepOutcome,
        wokeAt: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.generation = generation
        self.origin = origin
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.floorPercent = floorPercent
        self.bootID = bootID
        self.reasonCode = reasonCode
        self.reason = reason
        self.sleep = sleep
        self.wokeAt = wokeAt
    }

    public init(
        record: SessionRecord,
        endedAt: Date,
        reason: StopReason,
        sleep: SleepOutcome,
        wokeAt: Date? = nil
    ) {
        self.init(
            id: record.id,
            generation: record.generation,
            origin: record.origin,
            startedAt: record.startedAt,
            endedAt: RFC3339.string(from: endedAt),
            floorPercent: record.floorPercent,
            bootID: record.bootID,
            reasonCode: ReasonCode(reason).rawValue,
            reason: Copy.stopReason(reason),
            sleep: sleep,
            wokeAt: wokeAt.map { RFC3339.string(from: $0) }
        )
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id
        case generation
        case origin
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case floorPercent = "floor_pct"
        case bootID = "boot_id"
        case reasonCode = "reason_code"
        case reason
        case sleep
        case wokeAt = "woke_at"
    }
}

public enum StatusKind: String, Equatable, Sendable {
    case normal
    case ending
    case problem
}

public enum StatusLine: Equatable, Sendable {
    case off
    case on(remainingSeconds: Int, endsAtEpoch: Int64, kind: StatusKind)

    public var wire: String {
        switch self {
        case .off:
            return "off\n"
        case .on(let remaining, let epoch, let kind):
            return "on \(remaining) \(epoch) \(kind.rawValue)\n"
        }
    }

    public static func parse(_ text: String) -> StatusLine? {
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if trimmed == "off" { return .off }
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 4, parts[0] == "on",
            let remaining = Int(parts[1]),
            let epoch = Int64(parts[2]),
            let kind = StatusKind(rawValue: String(parts[3]))
        else {
            return nil
        }
        return .on(remainingSeconds: remaining, endsAtEpoch: epoch, kind: kind)
    }
}

public enum RecordLoad: Equatable, Sendable {
    case missing
    case valid(SessionRecord)
    case corrupt(preservedAs: URL)
}

public enum HeartbeatLoad: Equatable, Sendable {
    case missing
    case valid(Heartbeat)
    case corrupt
}

public enum StoreError: Error, Equatable, CustomStringConvertible {
    case lockTimeout
    case io(String)

    public var description: String {
        switch self {
        case .lockTimeout: "Timed out waiting for the roost lock."
        case .io(let message): message
        }
    }
}

/// Durable session files. `FileStore` is the on-disk implementation.
public protocol SessionStore: Sendable {
    func loadRecord() throws -> RecordLoad
    func saveRecord(_ record: SessionRecord) throws
    func deleteRecord() throws
    func writeHeartbeat(_ heartbeat: Heartbeat) throws
    func readHeartbeat() throws -> HeartbeatLoad
    func writeStatus(_ line: StatusLine) throws
    func readStatus() throws -> StatusLine?
    func appendLog(_ row: LogRow) throws
    func readLog(limit: Int) throws -> [LogRow]
    func updateNewestLog(_ mutate: (inout LogRow) throws -> Void) throws
    func withLock<T>(timeout: TimeInterval, _ body: () throws -> T) throws -> T
}
