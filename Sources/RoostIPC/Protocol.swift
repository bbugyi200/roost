import Foundation

public enum RoostIPC {
    public static let version = 1
    public static let maximumLineBytes = 64 * 1024
}

public enum SocketPaths {
    public static let daemon = "/var/run/roost/roostd.sock"

    /// Client override is intended for tests and development. Daemons always use `daemon`.
    public static func client(environment: [String: String] = ProcessInfo.processInfo.environment)
        -> String
    {
        guard let override = environment["ROOST_SOCKET"], !override.isEmpty else { return daemon }
        return override
    }

    public static func daemonPath(
        environment _: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        daemon
    }
}

public enum Operation: String, Codable, Sendable {
    case status
    case on
    case extend
    case off
    case subscribe
    case ack
    case log
}

public enum SleepMode: String, Codable, Sendable {
    case auto
    case now
    case never
}

public struct Request: Codable, Equatable, Sendable {
    public var version: Int
    public var id: String
    public var operation: Operation
    public var durationSeconds: Int?
    public var floorPercent: Int?
    public var origin: String?
    public var extensionSeconds: Int?
    public var sleep: SleepMode?
    public var reason: String?
    public var eventID: String?
    public var limit: Int?

    public init(
        id: String = UUID().uuidString.lowercased(),
        operation: Operation,
        version: Int = RoostIPC.version,
        durationSeconds: Int? = nil,
        floorPercent: Int? = nil,
        origin: String? = nil,
        extensionSeconds: Int? = nil,
        sleep: SleepMode? = nil,
        reason: String? = nil,
        eventID: String? = nil,
        limit: Int? = nil
    ) {
        self.version = version
        self.id = id
        self.operation = operation
        self.durationSeconds = durationSeconds
        self.floorPercent = floorPercent
        self.origin = origin
        self.extensionSeconds = extensionSeconds
        self.sleep = sleep
        self.reason = reason
        self.eventID = eventID
        self.limit = limit
    }

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case id
        case operation = "op"
        case durationSeconds = "duration_s"
        case floorPercent = "floor_pct"
        case origin
        case extensionSeconds = "by_s"
        case sleep
        case reason
        case eventID = "event_id"
        case limit
    }
}

public enum ErrorCode: String, Codable, Sendable, CaseIterable {
    case belowFloor = "below_floor"
    case tooHot = "too_hot"
    case foreignFlag = "foreign_flag"
    case policyMaximum = "policy_max"
    case active
    case inactive
    case batteryUnreadable = "battery_unreadable"
    case unauthorized
    case version
    case internalError = "internal"
}

public struct IPCError: Codable, Equatable, Sendable {
    public var code: ErrorCode
    public var message: String
    public var hint: String

    public init(code: ErrorCode, message: String, hint: String) {
        self.code = code
        self.message = message
        self.hint = hint
    }
}

public struct DaemonInfo: Codable, Equatable, Sendable {
    public var version: String
    public var reachable: Bool

    public init(version: String = "0.1.0", reachable: Bool = true) {
        self.version = version
        self.reachable = reachable
    }
}

public struct SessionSnapshot: Codable, Equatable, Sendable {
    public var id: String
    public var startedAt: String?
    public var endsAt: String
    public var remainingSeconds: Double
    public var floorPercent: Int
    public var origin: String
    public var maxEndsAt: String

    public init(
        id: String,
        startedAt: String? = nil,
        endsAt: String,
        remainingSeconds: Double,
        floorPercent: Int,
        origin: String,
        maxEndsAt: String
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.remainingSeconds = remainingSeconds
        self.floorPercent = floorPercent
        self.origin = origin
        self.maxEndsAt = maxEndsAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case startedAt = "started_at"
        case endsAt = "ends_at"
        case remainingSeconds = "remaining_seconds"
        case floorPercent = "floor_pct"
        case origin
        case maxEndsAt = "max_ends_at"
    }
}

public struct BatterySnapshot: Codable, Equatable, Sendable {
    public var percent: Int?
    public var onAC: Bool
    public var charging: Bool
    public var temperatureC: Double?

    public init(
        percent: Int? = nil, onAC: Bool = false, charging: Bool = false, temperatureC: Double? = nil
    ) {
        self.percent = percent
        self.onAC = onAC
        self.charging = charging
        self.temperatureC = temperatureC
    }

    enum CodingKeys: String, CodingKey {
        case percent = "pct"
        case onAC = "on_ac"
        case charging
        case temperatureC = "temp_c"
    }
}

public struct ProjectionSnapshot: Codable, Equatable, Sendable {
    public var reason: String
    public var at: String

    public init(reason: String = "battery_floor", at: String) {
        self.reason = reason
        self.at = at
    }
}

public struct SSHSessionSnapshot: Codable, Equatable, Sendable {
    public var host: String
    public var count: Int

    public init(host: String, count: Int = 1) {
        self.host = host
        self.count = count
    }
}

public struct LastSessionSnapshot: Codable, Equatable, Sendable {
    public var startedAt: String
    public var endedAt: String
    public var reason: String
    public var slept: Bool?
    public var id: String?
    public var origin: String?
    public var reasonCode: String?
    public var sleep: String?
    public var wokeAt: String?

    public init(
        startedAt: String,
        endedAt: String,
        reason: String,
        slept: Bool? = nil,
        id: String? = nil,
        origin: String? = nil,
        reasonCode: String? = nil,
        sleep: String? = nil,
        wokeAt: String? = nil
    ) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.reason = reason
        self.slept = slept
        self.id = id
        self.origin = origin
        self.reasonCode = reasonCode
        self.sleep = sleep
        self.wokeAt = wokeAt
    }

    enum CodingKeys: String, CodingKey {
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case reason
        case slept
        case id
        case origin
        case reasonCode = "reason_code"
        case sleep
        case wokeAt = "woke_at"
    }
}

public struct SessionLogEntry: Codable, Equatable, Sendable {
    public var startedAt: String
    public var endedAt: String
    public var reason: String
    public var slept: Bool?
    public var id: String?
    public var origin: String?
    public var reasonCode: String?
    public var sleep: String?
    public var wokeAt: String?

    public init(
        startedAt: String,
        endedAt: String,
        reason: String,
        slept: Bool? = nil,
        id: String? = nil,
        origin: String? = nil,
        reasonCode: String? = nil,
        sleep: String? = nil,
        wokeAt: String? = nil
    ) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.reason = reason
        self.slept = slept
        self.id = id
        self.origin = origin
        self.reasonCode = reasonCode
        self.sleep = sleep
        self.wokeAt = wokeAt
    }

    enum CodingKeys: String, CodingKey {
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case reason
        case slept
        case id
        case origin
        case reasonCode = "reason_code"
        case sleep
        case wokeAt = "woke_at"
    }
}

public struct ProblemSnapshot: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var hint: String

    public init(code: String, message: String, hint: String) {
        self.code = code
        self.message = message
        self.hint = hint
    }
}

public struct StateSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var daemon: DaemonInfo
    public var active: Bool
    public var session: SessionSnapshot?
    public var battery: BatterySnapshot
    public var lid: String
    public var thermal: String
    public var projectedEnd: ProjectionSnapshot?
    public var sshSessions: [SSHSessionSnapshot]
    public var last: LastSessionSnapshot?
    public var problem: ProblemSnapshot?

    public init(
        schemaVersion: Int = 1,
        daemon: DaemonInfo = DaemonInfo(),
        active: Bool = false,
        session: SessionSnapshot? = nil,
        battery: BatterySnapshot = BatterySnapshot(),
        lid: String = "unknown",
        thermal: String = "unknown",
        projectedEnd: ProjectionSnapshot? = nil,
        sshSessions: [SSHSessionSnapshot] = [],
        last: LastSessionSnapshot? = nil,
        problem: ProblemSnapshot? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.daemon = daemon
        self.active = active
        self.session = session
        self.battery = battery
        self.lid = lid
        self.thermal = thermal
        self.projectedEnd = projectedEnd
        self.sshSessions = sshSessions
        self.last = last
        self.problem = problem
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case daemon
        case active
        case session
        case battery
        case lid
        case thermal
        case projectedEnd = "projected_end"
        case sshSessions = "ssh_sessions"
        case last
        case problem
    }

    /// Shared CLI and app predicate for the ending-soon state.
    public func isEndingSoon(warnBefore: TimeInterval = 10 * 60, floorGap: Int = 5) -> Bool {
        guard let session else { return false }
        if session.remainingSeconds <= warnBefore { return true }
        if let percent = battery.percent, !battery.onAC,
            percent <= session.floorPercent + floorGap
        {
            return true
        }
        return thermal == "fair"
    }
}

public enum EventType: String, Codable, Sendable, CaseIterable {
    case state
    case started
    case warning
    case lid
    case ending
    case ended
    case problem
}

public struct Event: Codable, Equatable, Sendable {
    public var type: EventType
    public var eventID: String?
    public var needAck: Bool
    public var detail: String?
    public var reasonCode: String?
    public var reason: String?
    public var sleepExpected: Bool?
    public var sleep: String?
    public var warning: String?
    public var batteryPercent: Int?
    public var thresholdPercent: Int?

    public init(
        type: EventType, eventID: String? = nil, needAck: Bool = false, detail: String? = nil,
        reasonCode: String? = nil, reason: String? = nil, sleepExpected: Bool? = nil,
        sleep: String? = nil, warning: String? = nil, batteryPercent: Int? = nil,
        thresholdPercent: Int? = nil
    ) {
        self.type = type
        self.eventID = eventID
        self.needAck = needAck
        self.detail = detail
        self.reasonCode = reasonCode
        self.reason = reason
        self.sleepExpected = sleepExpected
        self.sleep = sleep
        self.warning = warning
        self.batteryPercent = batteryPercent
        self.thresholdPercent = thresholdPercent
    }

    enum CodingKeys: String, CodingKey {
        case type
        case eventID = "event_id"
        case needAck = "need_ack"
        case detail
        case reasonCode = "reason_code"
        case reason
        case sleepExpected = "sleep_expected"
        case sleep
        case warning
        case batteryPercent = "battery_pct"
        case thresholdPercent = "threshold_pct"
    }
}

public struct Response: Codable, Equatable, Sendable {
    public var version: Int
    public var id: String
    public var state: StateSnapshot
    public var error: IPCError?
    public var event: Event?
    public var log: [SessionLogEntry]?

    public init(
        id: String,
        state: StateSnapshot,
        version: Int = RoostIPC.version,
        error: IPCError? = nil,
        event: Event? = nil,
        log: [SessionLogEntry]? = nil
    ) {
        self.version = version
        self.id = id
        self.state = state
        self.error = error
        self.event = event
        self.log = log
    }

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case id
        case state
        case error
        case event
        case log
    }
}

public enum ProtocolError: Error, Equatable, CustomStringConvertible {
    case lineTooLong(limit: Int)
    case incompleteLine
    case malformedJSON(String)

    public var description: String {
        switch self {
        case .lineTooLong(let limit): "Protocol line exceeds \(limit) bytes."
        case .incompleteLine: "Protocol stream ended in the middle of a line."
        case .malformedJSON(let message): "Malformed protocol JSON: \(message)"
        }
    }
}

public enum ProtocolCodec {
    public static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(value)
        guard payload.count + 1 <= RoostIPC.maximumLineBytes else {
            throw ProtocolError.lineTooLong(limit: RoostIPC.maximumLineBytes)
        }
        var line = payload
        line.append(0x0A)
        return line
    }

    public static func decode<T: Decodable>(_ type: T.Type, line: Data) throws -> T {
        guard line.count <= RoostIPC.maximumLineBytes else {
            throw ProtocolError.lineTooLong(limit: RoostIPC.maximumLineBytes)
        }
        var payload = line
        if payload.last == 0x0A { payload.removeLast() }
        if payload.last == 0x0D { payload.removeLast() }
        do {
            return try JSONDecoder().decode(type, from: payload)
        } catch {
            throw ProtocolError.malformedJSON(String(describing: error))
        }
    }
}

/// Incremental NDJSON framing with a hard limit on both complete and partial lines.
public struct LineBuffer: Sendable {
    private var pending = Data()
    public let maximumLineBytes: Int

    public init(maximumLineBytes: Int = RoostIPC.maximumLineBytes) {
        self.maximumLineBytes = maximumLineBytes
    }

    public mutating func append(_ bytes: Data) throws -> [Data] {
        pending.append(bytes)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let length = pending.distance(from: pending.startIndex, to: newline)
            guard length + 1 <= maximumLineBytes else {
                throw ProtocolError.lineTooLong(limit: maximumLineBytes)
            }
            lines.append(Data(pending[..<newline]))
            pending.removeSubrange(...newline)
        }
        guard pending.count < maximumLineBytes else {
            throw ProtocolError.lineTooLong(limit: maximumLineBytes)
        }
        return lines
    }

    public func finish() throws {
        guard pending.isEmpty else { throw ProtocolError.incompleteLine }
    }
}
