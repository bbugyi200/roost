import Foundation
import RoostCore

public protocol TransactionDelay: Sendable {
    func wait(for seconds: TimeInterval)
}

public struct SystemTransactionDelay: TransactionDelay, Sendable {
    public init() {}

    public func wait(for seconds: TimeInterval) {
        guard seconds > 0 else { return }
        Thread.sleep(forTimeInterval: seconds)
    }
}

public struct NoTransactionDelay: TransactionDelay, Sendable {
    public init() {}
    public func wait(for seconds: TimeInterval) { _ = seconds }
}

public protocol AckWaiter: Sendable {
    func waitForAck(eventID: String, timeout: TimeInterval) -> Bool
}

public struct NoAckWaiter: AckWaiter, Sendable {
    public init() {}
    public func waitForAck(eventID: String, timeout: TimeInterval) -> Bool {
        _ = eventID
        _ = timeout
        return false
    }
}

public struct EndingEvent: Equatable, Sendable {
    public var eventID: String
    public var generation: UInt64
    public var reasonCode: String
    public var reason: String
    public var needAck: Bool
    public var sleepExpected: Bool

    public init(
        eventID: String, generation: UInt64, reasonCode: String, reason: String, needAck: Bool,
        sleepExpected: Bool = false
    ) {
        self.eventID = eventID
        self.generation = generation
        self.reasonCode = reasonCode
        self.reason = reason
        self.needAck = needAck
        self.sleepExpected = sleepExpected
    }
}

public protocol EndingEventSink: Sendable {
    func emitEnding(_ event: EndingEvent)
}

public struct NullEndingEventSink: EndingEventSink, Sendable {
    public init() {}
    public func emitEnding(_ event: EndingEvent) { _ = event }
}

public enum ServiceTransactionError: Error, Equatable, CustomStringConvertible, Sendable {
    case refused(Refusal)
    case internalError(String)
    case staleGeneration(expected: UInt64, actual: UInt64?)

    public var description: String {
        switch self {
        case .refused(let refusal): refusal.message
        case .internalError(let message): message
        case .staleGeneration(let expected, let actual):
            "Session generation changed (expected \(expected), found \(actual.map(String.init) ?? "none"))."
        }
    }
}

/// Starts a session under the durable mutation lock. A partially armed session is
/// retained as `arming` if rollback cannot prove that the flag is clear, so recovery
/// always has enough information to finish the rollback.
public struct StartTransaction: Sendable {
    let store: any SessionStore
    private let clock: any SessionClock
    private let sensors: any SensorSource
    private let flag: any FlagBackend
    private let delay: any TransactionDelay
    private let lockTimeout: TimeInterval
    private let flagTimeout: TimeInterval
    private let pollInterval: TimeInterval

    public init(
        store: any SessionStore,
        clock: any SessionClock,
        sensors: any SensorSource,
        flag: any FlagBackend,
        delay: any TransactionDelay = SystemTransactionDelay(),
        lockTimeout: TimeInterval = 5,
        flagTimeout: TimeInterval = 2,
        pollInterval: TimeInterval = 0.05
    ) {
        self.store = store
        self.clock = clock
        self.sensors = sensors
        self.flag = flag
        self.delay = delay
        self.lockTimeout = lockTimeout
        self.flagTimeout = flagTimeout
        self.pollInterval = max(pollInterval, 0.001)
    }

    @discardableResult
    public func run(_ request: PreflightRequest, policy inputPolicy: Policy) throws -> Session {
        try store.withLock(timeout: lockTimeout) {
            let loaded = try store.loadRecord()
            let previous: SessionRecord?
            switch loaded {
            case .missing:
                previous = nil
            case .corrupt:
                throw ServiceTransactionError.refused(.flagStateUnknown)
            case .valid(let record):
                if [.arming, .active, .ending].contains(record.status) {
                    throw ServiceTransactionError.refused(.alreadyActive)
                }
                previous = record
            }

            let newestLog = try store.readLog(limit: -1)
            let highestGeneration = max(
                previous?.generation ?? 0,
                newestLog.map(\.generation).max() ?? 0
            )
            guard highestGeneration < UInt64.max else {
                throw ServiceTransactionError.internalError("The session generation is exhausted.")
            }
            var readings = sensors.read()
            readings.flag = flag.read()
            var freshRequest = request
            freshRequest.now = clock.now()
            let preflight = Engine.preflight(
                request: freshRequest,
                readings: readings,
                policy: inputPolicy.clamped(),
                existing: previous?.makeSession()
            )
            var plan: SessionPlan
            switch preflight {
            case .success(let value): plan = value
            case .failure(let refusal): throw ServiceTransactionError.refused(refusal)
            }
            plan.session.generation = highestGeneration &+ 1
            plan.session.status = .arming
            let arming = SessionRecord(session: plan.session)
            try store.saveRecord(arming)

            do {
                try requireGeneration(arming.generation)
                try flag.write(true)
                guard waitForFlag(.on, timeout: flagTimeout) else {
                    throw ServiceTransactionError.internalError(
                        "The sleep-disabled flag did not verify on.")
                }
                try requireGeneration(arming.generation)
                var active = arming
                active.status = .active
                try store.saveRecord(active)
                guard let session = active.makeSession() else {
                    throw ServiceTransactionError.internalError(
                        "The active session record could not be decoded.")
                }
                return session
            } catch {
                let startError = error
                do {
                    try rollback(arming)
                } catch let rollbackError as ServiceTransactionError {
                    if case .internalError = rollbackError {
                        throw ServiceTransactionError.internalError(
                            "Start failed (\(startError)); rollback failed (\(rollbackError)).")
                    }
                    throw rollbackError
                } catch {
                    throw ServiceTransactionError.internalError(
                        "Start failed (\(startError)); rollback failed (\(error)).")
                }
                if let typedError = startError as? ServiceTransactionError { throw typedError }
                throw ServiceTransactionError.internalError(String(describing: startError))
            }
        }
    }

    private func rollback(_ arming: SessionRecord) throws {
        try requireGeneration(arming.generation)
        if flag.read() != .off {
            try requireGeneration(arming.generation)
            do {
                try flag.write(false)
            } catch {
                throw ServiceTransactionError.internalError(
                    "Start failed and rollback could not clear the flag: \(error)")
            }
            guard waitForFlag(.off, timeout: flagTimeout) else {
                throw ServiceTransactionError.internalError(
                    "Start failed and rollback could not verify the flag off.")
            }
        }
        try requireGeneration(arming.generation)
        try store.deleteRecord()
    }

    private func requireGeneration(_ expected: UInt64) throws {
        guard case .valid(let current) = try store.loadRecord(),
            current.generation == expected
        else {
            let actual: UInt64?
            if case .valid(let current) = try store.loadRecord() {
                actual = current.generation
            } else {
                actual = nil
            }
            throw ServiceTransactionError.staleGeneration(expected: expected, actual: actual)
        }
    }

    private func waitForFlag(_ desired: FlagState, timeout: TimeInterval) -> Bool {
        if flag.read() == desired { return true }
        var elapsed: TimeInterval = 0
        while elapsed < timeout {
            let pause = min(pollInterval, timeout - elapsed)
            delay.wait(for: pause)
            elapsed += pause
            if flag.read() == desired { return true }
        }
        return flag.read() == desired
    }
}

public enum EndResult: Equatable, Sendable {
    case ended(sleep: SleepOutcome, sleepRequestError: String?)
    case alreadyEnded
    case noSession
    case staleGeneration
    case clearFailed
    case corruptRecord
}

struct EndCompletion: Sendable {
    var result: EndResult
    var record: SessionRecord?
    var shouldRequestSleep: Bool
}

/// Shared idempotent end transaction. Call `run` for ordinary use; recovery and
/// failsafe use `runLocked` while holding the same store lock.
public struct EndTransaction: Sendable {
    let store: any SessionStore
    private let clock: any SessionClock
    private let sensors: any SensorSource
    private let flag: any FlagBackend
    private let sleep: any SleepBackend
    private let notifier: (any FallbackNotifier)?
    private let events: any EndingEventSink
    private let ackWaiter: any AckWaiter
    private let delay: any TransactionDelay
    private let lockTimeout: TimeInterval
    private let flagTimeout: TimeInterval
    private let pollInterval: TimeInterval

    public init(
        store: any SessionStore,
        clock: any SessionClock,
        sensors: any SensorSource,
        flag: any FlagBackend,
        sleep: any SleepBackend,
        notifier: (any FallbackNotifier)? = nil,
        events: any EndingEventSink = NullEndingEventSink(),
        ackWaiter: any AckWaiter = NoAckWaiter(),
        delay: any TransactionDelay = SystemTransactionDelay(),
        lockTimeout: TimeInterval = 5,
        flagTimeout: TimeInterval = 2,
        pollInterval: TimeInterval = 0.05
    ) {
        self.store = store
        self.clock = clock
        self.sensors = sensors
        self.flag = flag
        self.sleep = sleep
        self.notifier = notifier
        self.events = events
        self.ackWaiter = ackWaiter
        self.delay = delay
        self.lockTimeout = lockTimeout
        self.flagTimeout = flagTimeout
        self.pollInterval = max(pollInterval, 0.001)
    }

    public func run(
        generation: UInt64? = nil,
        reason: StopReason,
        sleepPolicy: SleepPolicy,
        ackBudget: TimeInterval? = nil
    ) throws -> EndResult {
        let budget = ackBudget ?? EndingPolicy.ackBudget(reasonCode: reason.reasonCode.rawValue)
        let completion = try store.withLock(timeout: lockTimeout) {
            guard case .valid(let record) = try store.loadRecord() else {
                switch try store.loadRecord() {
                case .missing:
                    return EndCompletion(result: .noSession, record: nil, shouldRequestSleep: false)
                case .corrupt:
                    return EndCompletion(
                        result: .corruptRecord, record: nil, shouldRequestSleep: false)
                case .valid: preconditionFailure("record load changed while holding the lock")
                }
            }
            if let generation, record.generation != generation {
                return EndCompletion(
                    result: .staleGeneration, record: nil, shouldRequestSleep: false)
            }
            return try runLocked(
                record: record,
                reason: reason,
                sleepPolicy: sleepPolicy,
                ackBudget: budget,
                preserveExistingEnd: true
            )
        }
        return completeAfterUnlock(completion)
    }

    func runLocked(
        record inputRecord: SessionRecord,
        reason: StopReason,
        sleepPolicy: SleepPolicy,
        ackBudget: TimeInterval,
        preserveExistingEnd: Bool
    ) throws -> EndCompletion {
        if inputRecord.status == .ended {
            try requireGeneration(inputRecord.generation)
            try store.deleteRecord()
            return EndCompletion(result: .alreadyEnded, record: nil, shouldRequestSleep: false)
        }

        try requireGeneration(inputRecord.generation)
        var record = inputRecord
        let wasEnding = record.status == .ending && preserveExistingEnd
        if !wasEnding {
            record.reasonCode = reason.reasonCode.rawValue
            record.reason = Copy.stopReason(reason)
            record.sleepPolicy = sleepPolicy
            record.sleep = nil
        }
        record.status = .ending
        try store.saveRecord(record)

        let eventID = UUID().uuidString.lowercased()
        let reasonCode = record.reasonCode ?? reason.reasonCode.rawValue
        let reasonText = record.reason ?? Copy.stopReason(reason)
        let eventReadings = sensors.read()
        let effectivePolicy = record.sleepPolicy ?? sleepPolicy
        let sleepExpected = Engine.shouldRequestSleep(
            policy: effectivePolicy, readings: eventReadings)
        events.emitEnding(
            EndingEvent(
                eventID: eventID,
                generation: record.generation,
                reasonCode: reasonCode,
                reason: reasonText,
                needAck: true,
                sleepExpected: sleepExpected
            ))
        if !ackWaiter.waitForAck(eventID: eventID, timeout: max(ackBudget, 0)) {
            if let notifier {
                let notification = Copy.stopNotification(
                    reasonText: reasonText,
                    sleepExpected: sleepExpected
                )
                notifier.post(
                    title: notification.title, body: notification.body, uid: record.ownerUID)
            }
            delay.wait(for: 1)
        }

        guard try clearFlag(record.generation) else {
            return EndCompletion(result: .clearFailed, record: record, shouldRequestSleep: false)
        }

        var readings = sensors.read()
        readings.flag = flag.read()
        let sleepOutcome = Self.sleepOutcome(policy: effectivePolicy, readings: readings)
        let rows = try store.readLog(limit: -1)
        if !rows.contains(where: { $0.id == record.id && $0.generation == record.generation }) {
            try store.appendLog(
                LogRow(
                    id: record.id,
                    generation: record.generation,
                    origin: record.origin,
                    startedAt: record.startedAt,
                    endedAt: RFC3339.string(from: clock.now().wall),
                    floorPercent: record.floorPercent,
                    bootID: record.bootID,
                    reasonCode: reasonCode,
                    reason: reasonText,
                    sleep: sleepOutcome
                ))
        }
        try requireGeneration(record.generation)
        record.status = .ended
        record.reasonCode = reasonCode
        record.reason = reasonText
        record.sleepPolicy = effectivePolicy
        record.sleep = sleepOutcome
        try store.saveRecord(record)
        try store.deleteRecord()
        return EndCompletion(
            result: .ended(sleep: sleepOutcome, sleepRequestError: nil),
            record: record,
            shouldRequestSleep: sleepOutcome == .requested
        )
    }

    func completeAfterUnlock(_ completion: EndCompletion) -> EndResult {
        guard completion.shouldRequestSleep else { return completion.result }
        do {
            try sleep.requestSleep()
            return completion.result
        } catch {
            return .ended(sleep: .requested, sleepRequestError: String(describing: error))
        }
    }

    private func clearFlag(_ generation: UInt64) throws -> Bool {
        for _ in 0..<3 {
            try requireGeneration(generation)
            do {
                try flag.write(false)
            } catch {
                continue
            }
            if waitForFlag(.off, timeout: flagTimeout) { return true }
        }
        return false
    }

    private func requireGeneration(_ expected: UInt64) throws {
        guard case .valid(let current) = try store.loadRecord(), current.generation == expected
        else {
            let actual: UInt64?
            if case .valid(let current) = try store.loadRecord() {
                actual = current.generation
            } else {
                actual = nil
            }
            throw ServiceTransactionError.staleGeneration(expected: expected, actual: actual)
        }
    }

    private func waitForFlag(_ desired: FlagState, timeout: TimeInterval) -> Bool {
        if flag.read() == desired { return true }
        var elapsed: TimeInterval = 0
        while elapsed < timeout {
            let pause = min(pollInterval, timeout - elapsed)
            delay.wait(for: pause)
            elapsed += pause
            if flag.read() == desired { return true }
        }
        return flag.read() == desired
    }

    public static func sleepOutcome(policy: SleepPolicy, readings: Readings) -> SleepOutcome {
        guard Engine.shouldRequestSleep(policy: policy, readings: readings) else {
            switch policy {
            case .never: return .skippedPolicy
            case .now: return .requested
            case .auto:
                guard readings.lid == .closed else {
                    return readings.lid == .open ? .skippedLidOpen : .skippedLidUnknown
                }
                return .skippedDesk
            }
        }
        return .requested
    }
}
