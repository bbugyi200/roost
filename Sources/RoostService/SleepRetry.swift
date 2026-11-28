import Foundation
import RoostCore

public enum SleepRetryStatus: Equatable, Sendable {
    case idle
    case waiting
    case confirmed
    case failed
    case stoppedBecauseLidOpened
}

/// Tracks the asynchronous sleep request after the end transaction releases its lock.
/// The daemon calls `tick` on its normal cadence and forwards the two power events.
public final class SleepRetryController: @unchecked Sendable {
    private struct Pending: Sendable {
        var id: String
        var generation: UInt64
        var startedContinuous: TimeInterval
        var initialUUID: String?
        var nextRetry: Int
        var anyRequestSucceeded: Bool
        var confirmed: Bool
    }

    private let lock = NSLock()
    private let store: any SessionStore
    private let clock: any SessionClock
    private let sensors: any SensorSource
    private let sleep: any SleepBackend
    private var pending: Pending?
    private var lastStatus: SleepRetryStatus = .idle

    private let retryTimes: [TimeInterval] = [5, 15, 30]

    public init(
        store: any SessionStore,
        clock: any SessionClock,
        sensors: any SensorSource,
        sleep: any SleepBackend
    ) {
        self.store = store
        self.clock = clock
        self.sensors = sensors
        self.sleep = sleep
    }

    /// Call after EndTransaction has made its one immediate request.
    public func begin(record: SessionRecord, initialRequestSucceeded: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard record.sleep == .requested else {
            pending = nil
            lastStatus = .idle
            return
        }
        pending = Pending(
            id: record.id,
            generation: record.generation,
            startedContinuous: clock.now().continuous,
            initialUUID: sleep.sleepWakeUUID(),
            nextRetry: 0,
            anyRequestSucceeded: initialRequestSucceeded,
            confirmed: false
        )
        lastStatus = .waiting
    }

    @discardableResult
    public func tick() throws -> SleepRetryStatus {
        lock.lock()
        defer { lock.unlock() }
        guard var active = pending else { return lastStatus }

        if hasWoken(from: active) {
            try updateLog(for: active) { row in row.sleep = .confirmed }
            active.confirmed = true
            pending = active
            lastStatus = .confirmed
            return lastStatus
        }
        if active.confirmed { return .confirmed }

        guard active.nextRetry < retryTimes.count else { return .waiting }
        guard clock.now().continuous - active.startedContinuous >= retryTimes[active.nextRetry]
        else { return .waiting }
        guard sensors.read().lid == .closed else {
            pending = nil
            lastStatus = .stoppedBecauseLidOpened
            return lastStatus
        }

        do {
            try sleep.requestSleep()
            active.anyRequestSucceeded = true
        } catch {
            // A later retry can still succeed. The error is reflected only after the
            // final retry has also failed.
        }
        active.nextRetry += 1
        if active.nextRetry == retryTimes.count, !active.anyRequestSucceeded {
            try updateLog(for: active) { row in row.sleep = .failed }
            pending = nil
            lastStatus = .failed
            return lastStatus
        }
        pending = active
        return .waiting
    }

    public func willSleep() throws {
        lock.lock()
        defer { lock.unlock() }
        guard var active = pending else { return }
        try updateLog(for: active) { row in row.sleep = .confirmed }
        active.confirmed = true
        pending = active
        lastStatus = .confirmed
    }

    public func hasPoweredOn() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let active = pending else { return }
        let wokeAt = RFC3339.string(from: clock.now().wall)
        let confirmed = hasWoken(from: active)
        try updateLog(for: active) { row in
            row.wokeAt = wokeAt
            if confirmed { row.sleep = .confirmed }
        }
        pending = nil
        lastStatus = confirmed ? .confirmed : .waiting
    }

    private func hasWoken(from active: Pending) -> Bool {
        guard let initialUUID = active.initialUUID,
            let currentUUID = sleep.sleepWakeUUID()
        else { return false }
        return currentUUID != initialUUID
    }

    private func updateLog(for active: Pending, _ mutate: (inout LogRow) -> Void) throws {
        try store.updateNewestLog { row in
            guard row.id == active.id, row.generation == active.generation else { return }
            mutate(&row)
        }
    }
}
