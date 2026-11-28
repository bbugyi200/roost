import Foundation
import RoostCore
import RoostIPC

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Wall and continuous time. Continuous time includes sleep.
public protocol SessionClock: Sendable {
    func now() -> EngineTime
}

/// Live sensors. `setOnChange` is the callback hook for lid, battery, and thermal.
public protocol SensorSource: Sendable {
    func read() -> Readings
    func setOnChange(_ handler: (@Sendable () -> Void)?)
}

/// Sole writer of `SleepDisabled` in production. Tests use fakes.
public protocol FlagBackend: Sendable {
    /// macOS implementation times out after 5 s. Fakes throw on demand.
    func write(_ on: Bool) throws
    func read() -> FlagState
}

/// Sleep request and power-event stream.
public protocol SleepBackend: Sendable {
    func requestSleep() throws
    func sleepWakeUUID() -> String?
    func setOnWillSleep(_ handler: (@Sendable () -> Void)?)
    func setOnHasPoweredOn(_ handler: (@Sendable () -> Void)?)
}

public protocol DisplaySleeper: Sendable {
    func displaySleepNow()
}

public protocol FallbackNotifier: Sendable {
    func post(title: String, body: String, uid: UInt32)
}

public protocol ServiceControl: Sendable {
    func killDaemon()
    func kickstartDaemon()
}

public protocol SSHSessionSource: Sendable {
    func sessions() -> [SSHSessionSnapshot]
}

/// Resolves an IP to a short name within 300 ms, falling back to the IP.
public protocol HostResolver: Sendable {
    func resolve(_ ip: String) -> String
}

/// Named to avoid Swift's `os.Logger`.
public protocol ServiceLogger: Sendable {
    func debug(_ message: String)
    func info(_ message: String)
    func warning(_ message: String)
    func error(_ message: String)
}

/// Portable clock: `mach_continuous_time` on Darwin, `CLOCK_BOOTTIME` on Linux.
public struct SystemClock: SessionClock, Sendable {
    public init() {}

    public func now() -> EngineTime {
        EngineTime(wall: Date(), continuous: Self.continuousTime())
    }

    public static func continuousTime() -> TimeInterval {
        #if canImport(Darwin)
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            let nanos = mach_continuous_time()
            let numer = TimeInterval(timebase.numer)
            let denom = TimeInterval(timebase.denom)
            guard denom > 0 else { return 0 }
            return TimeInterval(nanos) * numer / denom / 1_000_000_000
        #elseif canImport(Glibc)
            var timestamp = timespec()
            let result = clock_gettime(CLOCK_BOOTTIME, &timestamp)
            guard result == 0 else { return ProcessInfo.processInfo.systemUptime }
            return TimeInterval(timestamp.tv_sec)
                + TimeInterval(timestamp.tv_nsec) / 1_000_000_000
        #else
            return ProcessInfo.processInfo.systemUptime
        #endif
    }
}

public struct NullServiceLogger: ServiceLogger, Sendable {
    public init() {}
    public func debug(_ message: String) {}
    public func info(_ message: String) {}
    public func warning(_ message: String) {}
    public func error(_ message: String) {}
}

public struct FlagWriteError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public struct SleepRequestError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}
