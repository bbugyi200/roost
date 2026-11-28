import Foundation

public enum RoostCore {
    public static let schemaVersion = 1
    public static let version = "0.1.0"
}

public enum LidState: String, Codable, Sendable {
    case open
    case closed
    case unknown
}

public enum ThermalState: String, Codable, Sendable, CaseIterable {
    case nominal
    case fair
    case serious
    case critical
    case unknown
}

public enum FlagState: String, Codable, Sendable {
    case on
    case off
    case unknown
}

public enum SessionOrigin: Equatable, Sendable {
    case menu
    case cli
    case ssh(String)
    case notification

    public init?(wireValue: String) {
        switch wireValue {
        case "menu": self = .menu
        case "cli": self = .cli
        case "notification": self = .notification
        default:
            guard wireValue.hasPrefix("ssh{"), wireValue.hasSuffix("}") else { return nil }
            self = .ssh(String(wireValue.dropFirst(4).dropLast()))
        }
    }

    public var wireValue: String {
        switch self {
        case .menu: "menu"
        case .cli: "cli"
        case .ssh(let host): "ssh{\(host)}"
        case .notification: "notification"
        }
    }

    public var displayName: String {
        switch self {
        case .menu: "the menu bar"
        case .cli: "the command line"
        case .ssh(let host): host.isEmpty ? "SSH" : host
        case .notification: "a notification"
        }
    }
}

public enum SleepPolicy: String, Codable, Sendable {
    /// Sleep only when the lid is known closed and desk mode is not active.
    case auto
    /// Request sleep even when the lid is open.
    case now
    /// Never request sleep (for shutdown and uninstall paths).
    case never
}

public enum SessionStatus: String, Codable, Sendable {
    case arming
    case active
    case ending
    case ended
}

public struct Policy: Equatable, Sendable {
    public static let hardMaximumDuration: TimeInterval = 24 * 60 * 60
    public static let hardMinimumFloor = 5

    public var maxDuration: TimeInterval
    public var minFloor: Int
    public var warnBefore: TimeInterval
    public var warnFloorGap: Int
    public var maxBatteryTemperatureC: Double
    public var seriousThermalDuration: TimeInterval
    public var thermalStop: ThermalState

    public init(
        maxDuration: TimeInterval = 8 * 60 * 60,
        minFloor: Int = 10,
        warnBefore: TimeInterval = 10 * 60,
        warnFloorGap: Int = 5,
        maxBatteryTemperatureC: Double = 42,
        seriousThermalDuration: TimeInterval = 2 * 60,
        thermalStop: ThermalState = .serious
    ) {
        self.maxDuration = maxDuration
        self.minFloor = minFloor
        self.warnBefore = warnBefore
        self.warnFloorGap = warnFloorGap
        self.maxBatteryTemperatureC = maxBatteryTemperatureC
        self.seriousThermalDuration = seriousThermalDuration
        self.thermalStop = thermalStop
    }

    /// Applies root-owned hard bounds before policy is used to admit a session.
    public func clamped() -> Policy {
        var result = self
        result.maxDuration = min(max(result.maxDuration, 60), Self.hardMaximumDuration)
        result.minFloor = min(max(result.minFloor, Self.hardMinimumFloor), 95)
        result.warnBefore = max(result.warnBefore, 0)
        result.warnFloorGap = min(max(result.warnFloorGap, 0), 95)
        if !result.maxBatteryTemperatureC.isFinite || result.maxBatteryTemperatureC <= 0 {
            result.maxBatteryTemperatureC = 42
        }
        result.seriousThermalDuration = max(result.seriousThermalDuration, 0)
        result.thermalStop = result.thermalStop == .critical ? .critical : .serious
        return result
    }
}

public struct Readings: Equatable, Sendable {
    public var batteryPercent: Int?
    public var onAC: Bool
    public var charging: Bool
    public var packTemperatureC: Double?
    public var lid: LidState
    public var thermal: ThermalState
    public var deskMode: Bool?
    public var flag: FlagState
    public var consoleUID: UInt32?
    public var bootID: String?

    public init(
        batteryPercent: Int? = nil,
        onAC: Bool = false,
        charging: Bool = false,
        packTemperatureC: Double? = nil,
        lid: LidState = .unknown,
        thermal: ThermalState = .unknown,
        deskMode: Bool? = nil,
        flag: FlagState = .unknown,
        consoleUID: UInt32? = nil,
        bootID: String? = nil
    ) {
        self.batteryPercent = batteryPercent
        self.onAC = onAC
        self.charging = charging
        self.packTemperatureC = packTemperatureC
        self.lid = lid
        self.thermal = thermal
        self.deskMode = deskMode
        self.flag = flag
        self.consoleUID = consoleUID
        self.bootID = bootID
    }
}

public struct Session: Equatable, Sendable {
    public var id: String
    public var generation: UInt64
    public var ownerUID: UInt32
    public var origin: SessionOrigin
    public var startedAt: Date
    public var startedContinuous: TimeInterval
    public var deadlineContinuous: TimeInterval
    public var maximumDeadlineContinuous: TimeInterval
    public var endsAt: Date
    public var floorPercent: Int
    public var status: SessionStatus
    public var deadlineWarningSent: Bool
    public var floorWarningSent: Bool
    public var bootID: String?

    public init(
        id: String,
        generation: UInt64,
        ownerUID: UInt32,
        origin: SessionOrigin,
        startedAt: Date,
        startedContinuous: TimeInterval,
        deadlineContinuous: TimeInterval,
        maximumDeadlineContinuous: TimeInterval,
        endsAt: Date,
        floorPercent: Int,
        status: SessionStatus = .arming,
        deadlineWarningSent: Bool = false,
        floorWarningSent: Bool = false,
        bootID: String? = nil
    ) {
        self.id = id
        self.generation = generation
        self.ownerUID = ownerUID
        self.origin = origin
        self.startedAt = startedAt
        self.startedContinuous = startedContinuous
        self.deadlineContinuous = deadlineContinuous
        self.maximumDeadlineContinuous = maximumDeadlineContinuous
        self.endsAt = endsAt
        self.floorPercent = floorPercent
        self.status = status
        self.deadlineWarningSent = deadlineWarningSent
        self.floorWarningSent = floorWarningSent
        self.bootID = bootID
    }
}

public struct SessionPlan: Equatable, Sendable {
    public var session: Session

    public init(session: Session) {
        self.session = session
    }
}

public struct PreflightRequest: Equatable, Sendable {
    public var duration: TimeInterval
    public var floorPercent: Int
    public var ownerUID: UInt32
    public var origin: SessionOrigin
    public var now: EngineTime
    public var sessionID: String

    public init(
        duration: TimeInterval,
        floorPercent: Int,
        ownerUID: UInt32,
        origin: SessionOrigin,
        now: EngineTime,
        sessionID: String = UUID().uuidString.lowercased()
    ) {
        self.duration = duration
        self.floorPercent = floorPercent
        self.ownerUID = ownerUID
        self.origin = origin
        self.now = now
        self.sessionID = sessionID
    }
}

public enum Refusal: Error, Equatable, Sendable {
    case belowFloor(current: Int, floor: Int)
    case batteryUnreadable
    case tooHot(thermal: ThermalState, packTemperatureC: Double?, maximumC: Double)
    case foreignFlag
    case flagStateUnknown
    case alreadyActive
    case policyMaximum(requested: Int, maximum: Int)
    case durationTooShort
    case floorOutOfRange(requested: Int, minimum: Int, maximum: Int)

    public var code: String {
        switch self {
        case .belowFloor: "below_floor"
        case .batteryUnreadable: "battery_unreadable"
        case .tooHot: "too_hot"
        case .foreignFlag: "foreign_flag"
        case .flagStateUnknown: "foreign_flag"
        case .alreadyActive: "active"
        case .policyMaximum: "policy_max"
        case .durationTooShort: "policy_max"
        case .floorOutOfRange: "policy_max"
        }
    }

    public var message: String {
        Copy.refusalMessage(self)
    }

    public var hint: String {
        Copy.refusalHint(self)
    }
}

public enum StopReason: Equatable, Sendable {
    case deadline
    case batteryFloor(Int)
    case batteryUnreadable
    case thermalCritical
    case thermalSerious
    case batteryTooHot(Double)
    case stopped(SessionOrigin)
    case rebooted
    case shutdown
    case logout
    case externalFlagChange
    case flagStateUnknown
    case failsafeRecovery
    case uninstall

    public var description: String {
        Copy.stopReason(self)
    }
}

public struct EngineTime: Equatable, Sendable {
    public var wall: Date
    public var continuous: TimeInterval

    public init(wall: Date, continuous: TimeInterval) {
        self.wall = wall
        self.continuous = continuous
    }
}
