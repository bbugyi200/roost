import Foundation
import RoostCore
import RoostIPC
import RoostService

public final class FakeClock: SessionClock, @unchecked Sendable {
    private let lock = NSLock()
    private var wallValue: Date
    private var continuousValue: TimeInterval

    public init(
        wall: Date = Date(timeIntervalSince1970: 1_800_000_000), continuous: TimeInterval = 0
    ) {
        wallValue = wall
        continuousValue = continuous
    }

    public func now() -> EngineTime {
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

public final class FakeSensors: SensorSource, @unchecked Sendable {
    private let lock = NSLock()
    private var currentReadings: Readings
    private var onChangeHandler: (@Sendable () -> Void)?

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
            let handler = onChangeHandler
            lock.unlock()
            handler?()
        }
    }

    public func read() -> Readings { readings }

    public func setOnChange(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        onChangeHandler = handler
        lock.unlock()
    }
}

public final class FakeFlag: FlagBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var visibleState: FlagState
    private var committedState: FlagState
    private var writes: [FlagState] = []
    private var attempts: [FlagState] = []
    private var laggedReadsRemaining = 0
    public var writeError: FlagWriteError?
    public var onWriteError: FlagWriteError?
    public var offWriteError: FlagWriteError?
    public var lagReadsAfterWrite = 0

    public init(_ state: FlagState = .off) {
        visibleState = state
        committedState = state
    }

    public var state: FlagState {
        lock.lock()
        defer { lock.unlock() }
        return committedState
    }

    public var writeHistory: [FlagState] {
        lock.lock()
        defer { lock.unlock() }
        return writes
    }

    public var writeAttempts: [FlagState] {
        lock.lock()
        defer { lock.unlock() }
        return attempts
    }

    public func set(_ state: FlagState) {
        lock.lock()
        visibleState = state
        committedState = state
        laggedReadsRemaining = 0
        writes.append(state)
        lock.unlock()
    }

    public func write(_ on: Bool) throws {
        lock.lock()
        let newState: FlagState = on ? .on : .off
        attempts.append(newState)
        if let error = writeError ?? (on ? onWriteError : offWriteError) {
            lock.unlock()
            throw error
        }
        writes.append(newState)
        committedState = newState
        if lagReadsAfterWrite > 0 {
            laggedReadsRemaining = lagReadsAfterWrite
        } else {
            visibleState = newState
        }
        lock.unlock()
    }

    public func read() -> FlagState {
        lock.lock()
        defer { lock.unlock() }
        if laggedReadsRemaining > 0 {
            laggedReadsRemaining -= 1
            return visibleState
        }
        visibleState = committedState
        return committedState
    }
}

public struct FakeSleepRequest: Equatable, Sendable {
    public var policy: SleepPolicy
    public var requestedAt: EngineTime
}

public final class FakeSleep: SleepBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [FakeSleepRequest] = []
    private var onWillSleepHandler: (@Sendable () -> Void)?
    private var onHasPoweredOnHandler: (@Sendable () -> Void)?
    public var requestError: SleepRequestError?
    public var uuid: String?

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

    public func requestSleep() throws {
        lock.lock()
        if let requestError {
            lock.unlock()
            throw requestError
        }
        lock.unlock()
        request(.auto, at: EngineTime(wall: Date(), continuous: 0))
    }

    public func sleepWakeUUID() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return uuid
    }

    public func setOnWillSleep(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        onWillSleepHandler = handler
        lock.unlock()
    }

    public func setOnHasPoweredOn(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        onHasPoweredOnHandler = handler
        lock.unlock()
    }

    public func emitWillSleep() {
        lock.lock()
        let handler = onWillSleepHandler
        lock.unlock()
        handler?()
    }

    public func emitHasPoweredOn() {
        lock.lock()
        let handler = onHasPoweredOnHandler
        lock.unlock()
        handler?()
    }
}

public struct FakeSessionRecord: Equatable, Sendable {
    public var session: Session
    public var reason: StopReason?
    public var slept: Bool?
}

public final class FakeStore: SessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [FakeSessionRecord] = []
    private var currentRecord: SessionRecord?
    private var corruptPreserved: URL?
    private var heartbeat: Heartbeat?
    private var heartbeatCorrupt = false
    private var status: StatusLine?
    private var logRows: [LogRow] = []
    public var lockHeld = false
    public var saveFailuresRemaining = 0
    public var deleteFailuresRemaining = 0
    public var appendLogFailuresRemaining = 0
    public var onSaveRecord: (@Sendable (SessionRecord) -> Void)?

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

    public func loadRecord() throws -> RecordLoad {
        lock.lock()
        defer { lock.unlock() }
        if let currentRecord { return .valid(currentRecord) }
        if let corruptPreserved { return .corrupt(preservedAs: corruptPreserved) }
        return .missing
    }

    public func saveRecord(_ record: SessionRecord) throws {
        lock.lock()
        if saveFailuresRemaining > 0 {
            saveFailuresRemaining -= 1
            lock.unlock()
            throw StoreError.io("injected record write failure")
        }
        currentRecord = record
        corruptPreserved = nil
        let handler = onSaveRecord
        lock.unlock()
        handler?(record)
    }

    public func deleteRecord() throws {
        lock.lock()
        if deleteFailuresRemaining > 0 {
            deleteFailuresRemaining -= 1
            lock.unlock()
            throw StoreError.io("injected record delete failure")
        }
        currentRecord = nil
        corruptPreserved = nil
        lock.unlock()
    }

    public func markCorrupt(preservedAs url: URL) {
        lock.lock()
        currentRecord = nil
        corruptPreserved = url
        lock.unlock()
    }

    public func writeHeartbeat(_ heartbeat: Heartbeat) throws {
        lock.lock()
        self.heartbeat = heartbeat
        heartbeatCorrupt = false
        lock.unlock()
    }

    public func readHeartbeat() throws -> HeartbeatLoad {
        lock.lock()
        defer { lock.unlock() }
        if heartbeatCorrupt { return .corrupt }
        if let heartbeat { return .valid(heartbeat) }
        return .missing
    }

    public func markHeartbeatCorrupt() {
        lock.lock()
        heartbeatCorrupt = true
        lock.unlock()
    }

    public func writeStatus(_ line: StatusLine) throws {
        lock.lock()
        status = line
        lock.unlock()
    }

    public func readStatus() throws -> StatusLine? {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    public func appendLog(_ row: LogRow) throws {
        lock.lock()
        if appendLogFailuresRemaining > 0 {
            appendLogFailuresRemaining -= 1
            lock.unlock()
            throw StoreError.io("injected log append failure")
        }
        logRows.append(row)
        lock.unlock()
    }

    public func readLog(limit: Int) throws -> [LogRow] {
        lock.lock()
        defer { lock.unlock() }
        let newestFirst = Array(logRows.reversed())
        if limit < 0 { return newestFirst }
        return Array(newestFirst.prefix(limit))
    }

    public func updateNewestLog(_ mutate: (inout LogRow) throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !logRows.isEmpty else { return }
        try mutate(&logRows[logRows.count - 1])
    }

    public func withLock<T>(timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        lock.lock()
        if lockHeld {
            lock.unlock()
            throw StoreError.lockTimeout
        }
        lockHeld = true
        lock.unlock()
        defer {
            lock.lock()
            lockHeld = false
            lock.unlock()
        }
        _ = timeout
        return try body()
    }
}

public struct FakeNotification: Equatable, Sendable {
    public var title: String
    public var body: String
    public var eventID: String?
    public var uid: UInt32
}

public final class FakeNotifier: FallbackNotifier, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [FakeNotification] = []

    public init() {}

    public var notifications: [FakeNotification] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func post(title: String, body: String, eventID: String? = nil, uid: UInt32 = 0) {
        lock.lock()
        values.append(
            FakeNotification(title: title, body: body, eventID: eventID, uid: uid))
        lock.unlock()
    }

    public func post(title: String, body: String, uid: UInt32) {
        post(title: title, body: body, eventID: nil, uid: uid)
    }
}

public final class FakeDisplaySleeper: DisplaySleeper, @unchecked Sendable {
    private let lock = NSLock()
    private var callCount = 0

    public init() {}

    public var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return callCount
    }

    public func displaySleepNow() {
        lock.lock()
        callCount += 1
        lock.unlock()
    }
}

public final class FakeServiceControl: ServiceControl, @unchecked Sendable {
    private let lock = NSLock()
    private var kills = 0
    private var kickstarts = 0

    public init() {}

    public var killCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return kills
    }

    public var kickstartCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return kickstarts
    }

    public var onKill: (@Sendable () -> Void)?

    public func killDaemon() {
        lock.lock()
        kills += 1
        let handler = onKill
        lock.unlock()
        handler?()
    }

    public func kickstartDaemon() {
        lock.lock()
        kickstarts += 1
        lock.unlock()
    }
}

public final class FakeSSHSessions: SSHSessionSource, @unchecked Sendable {
    private let lock = NSLock()
    private var current: [SSHSessionSnapshot]

    public init(_ sessions: [SSHSessionSnapshot] = []) { current = sessions }

    public var sessionsValue: [SSHSessionSnapshot] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }

    public func sessions() -> [SSHSessionSnapshot] { sessionsValue }
}

public final class FakeHostResolver: HostResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var mapping: [String: String]

    public init(_ mapping: [String: String] = [:]) { self.mapping = mapping }

    public func resolve(_ ip: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return mapping[ip] ?? ip
    }

    public func map(_ ip: String, to name: String) {
        lock.lock()
        mapping[ip] = name
        lock.unlock()
    }
}

public final class FakeLogger: ServiceLogger, @unchecked Sendable {
    public struct Entry: Equatable, Sendable {
        public var level: String
        public var message: String
    }

    private let lock = NSLock()
    private var values: [Entry] = []

    public init() {}

    public var entries: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func debug(_ message: String) { append("debug", message) }
    public func info(_ message: String) { append("info", message) }
    public func warning(_ message: String) { append("warning", message) }
    public func error(_ message: String) { append("error", message) }

    private func append(_ level: String, _ message: String) {
        lock.lock()
        values.append(Entry(level: level, message: message))
        lock.unlock()
    }
}

public final class FakeTransactionDelay: TransactionDelay, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TimeInterval] = []

    public init() {}

    public var waits: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func wait(for seconds: TimeInterval) {
        lock.lock()
        values.append(seconds)
        lock.unlock()
    }
}

public final class FakeAckWaiter: AckWaiter, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(String, TimeInterval)] = []
    public var acknowledges = false

    public init(acknowledges: Bool = false) { self.acknowledges = acknowledges }

    public var waits: [(String, TimeInterval)] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func waitForAck(eventID: String, timeout: TimeInterval) -> Bool {
        lock.lock()
        values.append((eventID, timeout))
        let result = acknowledges
        lock.unlock()
        return result
    }
}

public final class FakeEndingEventSink: EndingEventSink, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [EndingEvent] = []

    public init() {}

    public var events: [EndingEvent] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func emitEnding(_ event: EndingEvent) {
        lock.lock()
        values.append(event)
        lock.unlock()
    }
}

public final class FakeDaemonStatusProbe: DaemonStatusProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var result: Bool
    private var timeouts: [TimeInterval] = []

    public init(responsive: Bool = false) { result = responsive }

    public var responsive: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return result
        }
        set {
            lock.lock()
            result = newValue
            lock.unlock()
        }
    }

    public var probeTimeouts: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return timeouts
    }

    public func isResponsive(timeout: TimeInterval) -> Bool {
        lock.lock()
        timeouts.append(timeout)
        let value = result
        lock.unlock()
        return value
    }
}
