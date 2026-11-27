import Foundation
import RoostCore

public final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var wallValue: Date
    private var continuousValue: TimeInterval

    public init(
        wall: Date = Date(timeIntervalSince1970: 1_800_000_000), continuous: TimeInterval = 0
    ) {
        wallValue = wall
        continuousValue = continuous
    }

    public var now: EngineTime {
        lock.lock()
        defer { lock.unlock() }
        return EngineTime(wall: wallValue, continuous: continuousValue)
    }

    public func advance(_ seconds: TimeInterval) {
        lock.lock()
        wallValue = wallValue.addingTimeInterval(seconds)
        continuousValue += seconds
        lock.unlock()
    }

    public func jumpWallClock(by seconds: TimeInterval) {
        lock.lock()
        wallValue = wallValue.addingTimeInterval(seconds)
        lock.unlock()
    }
}

public final class FakeSensors: @unchecked Sendable {
    private let lock = NSLock()
    private var currentReadings: Readings

    public init(_ readings: Readings = Readings()) { currentReadings = readings }

    public var readings: Readings {
        get {
            lock.lock()
            defer { lock.unlock() }
            return currentReadings
        }
        set {
            lock.lock()
            currentReadings = newValue
            lock.unlock()
        }
    }
}

public final class FakeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: FlagState
    private var writes: [FlagState] = []

    public init(_ state: FlagState = .off) { value = state }

    public var state: FlagState {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public var writeHistory: [FlagState] {
        lock.lock()
        defer { lock.unlock() }
        return writes
    }

    public func set(_ state: FlagState) {
        lock.lock()
        value = state
        writes.append(state)
        lock.unlock()
    }
}

public struct FakeSleepRequest: Equatable, Sendable {
    public var policy: SleepPolicy
    public var requestedAt: EngineTime
}

public final class FakeSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [FakeSleepRequest] = []

    public init() {}

    public var requests: [FakeSleepRequest] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func request(_ policy: SleepPolicy, at time: EngineTime) {
        lock.lock()
        values.append(FakeSleepRequest(policy: policy, requestedAt: time))
        lock.unlock()
    }
}

public struct FakeSessionRecord: Equatable, Sendable {
    public var session: Session
    public var reason: StopReason?
    public var slept: Bool?
}

public final class FakeStore: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [FakeSessionRecord] = []

    public init() {}

    public var sessions: [FakeSessionRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public func append(_ record: FakeSessionRecord) {
        lock.lock()
        records.append(record)
        lock.unlock()
    }
}

public struct FakeNotification: Equatable, Sendable {
    public var title: String
    public var body: String
    public var eventID: String?
}

public final class FakeNotifier: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [FakeNotification] = []

    public init() {}

    public var notifications: [FakeNotification] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func post(title: String, body: String, eventID: String? = nil) {
        lock.lock()
        values.append(FakeNotification(title: title, body: body, eventID: eventID))
        lock.unlock()
    }
}
