import Foundation
import RoostCore

public enum RecoveryProblem: Equatable, Sendable {
    case foreignFlag
    case flagUnknown
    case corruptRecord
    case clearFailed
    case invalidRecord
}

public enum RecoveryAction: Equatable, Sendable {
    case idle
    case resumed(Session)
    case startAborted
    case removedEndedRecord
    case endAttempted
    case problem(RecoveryProblem)
}

public struct RecoveryReport: Equatable, Sendable {
    public var action: RecoveryAction
    public var endResult: EndResult?

    public init(action: RecoveryAction, endResult: EndResult? = nil) {
        self.action = action
        self.endResult = endResult
    }
}

/// Startup reconciliation. Run it under the shared store lock before accepting
/// socket requests.
public struct Recovery: Sendable {
    private let store: any SessionStore
    private let sensors: any SensorSource
    private let flag: any FlagBackend
    private let endTransaction: EndTransaction
    private let delay: any TransactionDelay
    private let lockTimeout: TimeInterval
    private let flagTimeout: TimeInterval
    private let pollInterval: TimeInterval

    public init(
        store: any SessionStore,
        sensors: any SensorSource,
        flag: any FlagBackend,
        endTransaction: EndTransaction,
        delay: any TransactionDelay = SystemTransactionDelay(),
        lockTimeout: TimeInterval = 5,
        flagTimeout: TimeInterval = 2,
        pollInterval: TimeInterval = 0.05
    ) {
        self.store = store
        self.sensors = sensors
        self.flag = flag
        self.endTransaction = endTransaction
        self.delay = delay
        self.lockTimeout = lockTimeout
        self.flagTimeout = flagTimeout
        self.pollInterval = max(pollInterval, 0.001)
    }

    public func run() throws -> RecoveryReport {
        var deferredEnd: EndCompletion?
        let report = try store.withLock(timeout: lockTimeout) {
            switch try store.loadRecord() {
            case .missing:
                let currentFlag = flag.read()
                if currentFlag == .on { return RecoveryReport(action: .problem(.foreignFlag)) }
                if currentFlag == .unknown { return RecoveryReport(action: .problem(.flagUnknown)) }
                return RecoveryReport(action: .idle)

            case .corrupt:
                return RecoveryReport(action: .problem(.corruptRecord))

            case .valid(let record):
                if record.status == .ended {
                    try store.deleteRecord()
                    return RecoveryReport(action: .removedEndedRecord)
                }
                guard record.makeSession() != nil else {
                    return RecoveryReport(action: .problem(.invalidRecord))
                }
                let readings = freshReadings()
                if bootChanged(record: record, currentBootID: readings.bootID) {
                    deferredEnd = try endTransaction.runLocked(
                        record: record,
                        reason: .rebooted,
                        sleepPolicy: .auto,
                        ackBudget: 1,
                        preserveExistingEnd: false
                    )
                    return RecoveryReport(action: .endAttempted)
                }

                switch record.status {
                case .arming:
                    guard try rollbackArming(record) else {
                        return RecoveryReport(action: .problem(.clearFailed))
                    }
                    try store.deleteRecord()
                    return RecoveryReport(action: .startAborted)

                case .active:
                    switch readings.flag {
                    case .on:
                        guard let session = record.makeSession() else {
                            return RecoveryReport(action: .problem(.invalidRecord))
                        }
                        return RecoveryReport(action: .resumed(session))
                    case .off:
                        deferredEnd = try endTransaction.runLocked(
                            record: record,
                            reason: .externalFlagChange,
                            sleepPolicy: .auto,
                            ackBudget: 1,
                            preserveExistingEnd: false
                        )
                        return RecoveryReport(action: .endAttempted)
                    case .unknown:
                        deferredEnd = try endTransaction.runLocked(
                            record: record,
                            reason: .flagStateUnknown,
                            sleepPolicy: .auto,
                            ackBudget: 1,
                            preserveExistingEnd: false
                        )
                        return RecoveryReport(action: .endAttempted)
                    }

                case .ending:
                    deferredEnd = try endTransaction.runLocked(
                        record: record,
                        reason: Self.reason(from: record),
                        sleepPolicy: record.sleepPolicy ?? .auto,
                        ackBudget: 1,
                        preserveExistingEnd: true
                    )
                    return RecoveryReport(action: .endAttempted)

                case .ended:
                    // Handled before the boot check above.
                    return RecoveryReport(action: .removedEndedRecord)
                }
            }
        }

        guard let deferredEnd else { return report }
        let result = endTransaction.completeAfterUnlock(deferredEnd)
        return RecoveryReport(action: report.action, endResult: result)
    }

    private func freshReadings() -> Readings {
        var readings = sensors.read()
        readings.flag = flag.read()
        return readings
    }

    private func bootChanged(record: SessionRecord, currentBootID: String?) -> Bool {
        guard let recordedBootID = record.bootID, let currentBootID else { return false }
        return recordedBootID != currentBootID
    }

    private func rollbackArming(_ record: SessionRecord) throws -> Bool {
        if flag.read() == .off { return true }
        for _ in 0..<3 {
            try requireGeneration(record.generation)
            do {
                try flag.write(false)
            } catch {
                continue
            }
            if waitForFlag(.off) { return true }
        }
        return false
    }

    private func requireGeneration(_ expected: UInt64) throws {
        guard case .valid(let current) = try store.loadRecord(), current.generation == expected
        else {
            throw ServiceTransactionError.staleGeneration(expected: expected, actual: nil)
        }
    }

    private func waitForFlag(_ desired: FlagState) -> Bool {
        if flag.read() == desired { return true }
        var elapsed: TimeInterval = 0
        while elapsed < flagTimeout {
            let pause = min(pollInterval, flagTimeout - elapsed)
            delay.wait(for: pause)
            elapsed += pause
            if flag.read() == desired { return true }
        }
        return flag.read() == desired
    }

    private static func reason(from record: SessionRecord) -> StopReason {
        switch record.reasonCode {
        case "deadline": .deadline
        case "battery_floor": .batteryFloor(record.floorPercent)
        case "battery_unreadable": .batteryUnreadable
        case "thermal_critical": .thermalCritical
        case "thermal_serious": .thermalSerious
        case "battery_too_hot": .batteryTooHot(0)
        case "stopped": .stopped(SessionOrigin(wireValue: record.origin) ?? .cli)
        case "rebooted": .rebooted
        case "shutdown": .shutdown
        case "logout": .logout
        case "external_flag_change": .externalFlagChange
        case "flag_state_unknown": .flagStateUnknown
        case "failsafe_recovery": .failsafeRecovery
        case "uninstall": .uninstall
        default: .flagStateUnknown
        }
    }
}

public protocol DaemonStatusProbe: Sendable {
    func isResponsive(timeout: TimeInterval) -> Bool
}

public struct UnresponsiveDaemonProbe: DaemonStatusProbe, Sendable {
    public init() {}
    public func isResponsive(timeout: TimeInterval) -> Bool {
        _ = timeout
        return false
    }
}

public enum FailsafeAction: Equatable, Sendable {
    case noRecord
    case foreignFlag
    case flagUnknown
    case notTriggered
    case ended
    case clearFailed
    case lockFailed
    case corruptRecord
    case staleGeneration

    /// Stable snake_case name for the failsafe stamp and logs.
    public var wireName: String {
        switch self {
        case .noRecord: "no_record"
        case .foreignFlag: "foreign_flag"
        case .flagUnknown: "flag_unknown"
        case .notTriggered: "not_triggered"
        case .ended: "ended"
        case .clearFailed: "clear_failed"
        case .lockFailed: "lock_failed"
        case .corruptRecord: "corrupt_record"
        case .staleGeneration: "stale_generation"
        }
    }
}

public struct FailsafeReport: Equatable, Sendable {
    public var action: FailsafeAction
    public var exitCode: Int
    public var endResult: EndResult?

    public init(action: FailsafeAction, exitCode: Int, endResult: EndResult? = nil) {
        self.action = action
        self.exitCode = exitCode
        self.endResult = endResult
    }
}

/// One-shot failsafe pass. It never touches the flag without a durable record.
public struct Failsafe: Sendable {
    private let store: any SessionStore
    private let clock: any SessionClock
    private let sensors: any SensorSource
    private let flag: any FlagBackend
    private let endTransaction: EndTransaction
    private let statusProbe: any DaemonStatusProbe
    private let serviceControl: any ServiceControl
    private let lockTimeout: TimeInterval

    public init(
        store: any SessionStore,
        clock: any SessionClock,
        sensors: any SensorSource,
        flag: any FlagBackend,
        endTransaction: EndTransaction,
        statusProbe: any DaemonStatusProbe,
        serviceControl: any ServiceControl,
        lockTimeout: TimeInterval = 5
    ) {
        self.store = store
        self.clock = clock
        self.sensors = sensors
        self.flag = flag
        self.endTransaction = endTransaction
        self.statusProbe = statusProbe
        self.serviceControl = serviceControl
        self.lockTimeout = lockTimeout
    }

    public func run(force: Bool = false, reason forcedReason: StopReason = .uninstall)
        -> FailsafeReport
    {
        let firstLoad: RecordLoad
        do {
            firstLoad = try store.loadRecord()
        } catch {
            return FailsafeReport(action: .corruptRecord, exitCode: 1)
        }
        switch firstLoad {
        case .missing:
            switch flag.read() {
            case .on: return FailsafeReport(action: .foreignFlag, exitCode: 0)
            case .off: return FailsafeReport(action: .noRecord, exitCode: 0)
            case .unknown: return FailsafeReport(action: .flagUnknown, exitCode: 1)
            }
        case .corrupt:
            return FailsafeReport(action: .corruptRecord, exitCode: 1)
        case .valid(let record) where record.status == .ended:
            do {
                try store.withLock(timeout: lockTimeout) { try store.deleteRecord() }
                return FailsafeReport(action: .noRecord, exitCode: 0)
            } catch {
                return FailsafeReport(action: .lockFailed, exitCode: 1)
            }
        case .valid(let record):
            guard force || shouldAct(record) else {
                return FailsafeReport(action: .notTriggered, exitCode: 0)
            }
        }

        var completion: EndCompletion?
        let action: FailsafeAction
        do {
            action = try store.withLock(timeout: lockTimeout) {
                try actLocked(force: force, forcedReason: forcedReason, completion: &completion)
            }
        } catch StoreError.lockTimeout {
            serviceControl.killDaemon()
            do {
                action = try store.withLock(timeout: lockTimeout) {
                    try actLocked(force: force, forcedReason: forcedReason, completion: &completion)
                }
            } catch {
                return FailsafeReport(action: .lockFailed, exitCode: 1)
            }
        } catch {
            return FailsafeReport(action: .lockFailed, exitCode: 1)
        }

        guard action == .ended || action == .clearFailed else {
            let exitCode = [.lockFailed, .corruptRecord, .staleGeneration].contains(action) ? 1 : 0
            return FailsafeReport(action: action, exitCode: exitCode)
        }
        let endResult = completion.map(endTransaction.completeAfterUnlock)
        serviceControl.kickstartDaemon()
        if action == .clearFailed || endResult == .clearFailed {
            return FailsafeReport(action: .clearFailed, exitCode: 1, endResult: endResult)
        }
        if case .ended? = endResult {
            return FailsafeReport(action: .ended, exitCode: 0, endResult: endResult)
        }
        return FailsafeReport(action: action, exitCode: 0, endResult: endResult)
    }

    private func shouldAct(_ record: SessionRecord) -> Bool {
        guard [.arming, .active, .ending].contains(record.status) else { return false }
        let now = clock.now()
        let currentBootID = sensors.read().bootID
        let bootChanged: Bool
        if let currentBootID, let recordBootID = record.bootID {
            bootChanged = currentBootID != recordBootID
        } else {
            bootChanged = false
        }
        let deadlinePassed: Bool
        if let currentBootID, let recordBootID = record.bootID, currentBootID == recordBootID {
            deadlinePassed = now.continuous - record.deadlineContinuous > 60
        } else {
            deadlinePassed = false
        }
        var heartbeatStaleAndUnresponsive = false
        if case .valid(let heartbeat) = try? store.readHeartbeat(),
            now.wall.timeIntervalSince1970 - heartbeat.wallEpoch > 90
        {
            heartbeatStaleAndUnresponsive = !statusProbe.isResponsive(timeout: 2)
        }
        return bootChanged || deadlinePassed || heartbeatStaleAndUnresponsive
    }

    private func actLocked(
        force: Bool,
        forcedReason: StopReason,
        completion: inout EndCompletion?
    ) throws -> FailsafeAction {
        guard case .valid(let current) = try store.loadRecord() else {
            if case .corrupt = try store.loadRecord() { return .corruptRecord }
            return .noRecord
        }
        if current.status == .ended {
            try store.deleteRecord()
            return .noRecord
        }
        guard force || shouldAct(current) else { return .notTriggered }
        guard current.generation < UInt64.max else { return .staleGeneration }
        var bumped = current
        bumped.generation += 1
        try store.saveRecord(bumped)
        let result = try endTransaction.runLocked(
            record: bumped,
            reason: force ? forcedReason : .failsafeRecovery,
            sleepPolicy: force ? .never : .auto,
            ackBudget: 1,
            preserveExistingEnd: false
        )
        completion = result
        switch result.result {
        case .clearFailed: return .clearFailed
        case .staleGeneration: return .staleGeneration
        case .corruptRecord: return .corruptRecord
        default: return .ended
        }
    }
}
