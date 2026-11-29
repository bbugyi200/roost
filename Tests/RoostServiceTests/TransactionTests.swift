import Foundation
import RoostCore
import RoostTestSupport
import Testing

@testable import RoostService

struct TransactionTests {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func startUsesFreshPreflightAndSeedsGenerationFromHistory() throws {
        let store = FakeStore()
        let flag = FakeFlag(.off)
        let clock = FakeClock(wall: startDate, continuous: 100)
        let sensors = FakeSensors(readings(flag: .off))
        try store.appendLog(logRow(generation: 8))

        let transaction = startTransaction(store: store, clock: clock, sensors: sensors, flag: flag)
        let session = try transaction.run(request(), policy: Policy())

        #expect(session.generation == 9)
        #expect(session.status == .active)
        #expect(session.startedAt == startDate)
        #expect(flag.state == .on)
        guard case .valid(let record) = try store.loadRecord() else {
            Issue.record("expected a durable active record")
            return
        }
        #expect(record.status == .active)
        #expect(record.generation == 9)
    }

    @Test func startRefusalDoesNotWriteTheFlagOrRecord() throws {
        let store = FakeStore()
        let flag = FakeFlag(.off)
        let transaction = startTransaction(
            store: store,
            clock: FakeClock(wall: startDate, continuous: 100),
            sensors: FakeSensors(readings(batteryPercent: 15, onAC: false, flag: .off)),
            flag: flag
        )
        do {
            _ = try transaction.run(request(), policy: Policy())
            Issue.record("expected below-floor refusal")
        } catch let error as ServiceTransactionError {
            #expect(error == .refused(.belowFloor(current: 15, floor: 20)))
        }
        #expect(flag.writeHistory.isEmpty)
        #expect(try store.loadRecord() == .missing)
    }

    @Test func startRollsBackWhenFlagWriteOrActiveRecordWriteFails() throws {
        do {
            let store = FakeStore()
            store.saveFailuresRemaining = 1
            let flag = FakeFlag(.off)
            let transaction = startTransaction(
                store: store,
                clock: FakeClock(wall: startDate, continuous: 100),
                sensors: FakeSensors(readings(flag: .off)),
                flag: flag
            )
            #expect(throws: StoreError.self) {
                try transaction.run(request(), policy: Policy())
            }
            #expect(flag.writeAttempts.isEmpty)
            #expect(try store.loadRecord() == .missing)
        }

        do {
            let store = FakeStore()
            let flag = FakeFlag(.off)
            flag.onWriteError = FlagWriteError("denied")
            let transaction = startTransaction(
                store: store,
                clock: FakeClock(wall: startDate, continuous: 100),
                sensors: FakeSensors(readings(flag: .off)),
                flag: flag
            )
            #expect(throws: ServiceTransactionError.self) {
                try transaction.run(request(), policy: Policy())
            }
            #expect(flag.state == .off)
            #expect(try store.loadRecord() == .missing)
        }

        do {
            let store = FakeStore()
            store.onSaveRecord = { record in
                if record.status == .arming { store.saveFailuresRemaining = 1 }
            }
            let flag = FakeFlag(.off)
            let transaction = startTransaction(
                store: store,
                clock: FakeClock(wall: startDate, continuous: 100),
                sensors: FakeSensors(readings(flag: .off)),
                flag: flag
            )
            #expect(throws: ServiceTransactionError.self) {
                try transaction.run(request(), policy: Policy())
            }
            #expect(flag.state == .off)
            #expect(try store.loadRecord() == .missing)
        }
    }

    @Test func failedStartRollbackRetainsArmingRecordForRecovery() throws {
        let store = FakeStore()
        store.onSaveRecord = { record in
            if record.status == .arming { store.saveFailuresRemaining = 1 }
        }
        let flag = FakeFlag(.off)
        flag.offWriteError = FlagWriteError("clear denied")
        let transaction = startTransaction(
            store: store,
            clock: FakeClock(wall: startDate, continuous: 100),
            sensors: FakeSensors(readings(flag: .off)),
            flag: flag
        )

        #expect(throws: ServiceTransactionError.self) {
            try transaction.run(request(), policy: Policy())
        }
        #expect(flag.state == .on)
        guard case .valid(let record) = try store.loadRecord() else {
            Issue.record("arming record must remain when rollback cannot verify off")
            return
        }
        #expect(record.status == .arming)
    }

    @Test func startWaitsForLaggedFlagReadbackBeforeActivating() throws {
        let store = FakeStore()
        let flag = FakeFlag(.off)
        flag.lagReadsAfterWrite = 2
        let delay = FakeTransactionDelay()
        let transaction = StartTransaction(
            store: store,
            clock: FakeClock(wall: startDate, continuous: 100),
            sensors: FakeSensors(readings(flag: .off)),
            flag: flag,
            delay: delay,
            flagTimeout: 0.01,
            pollInterval: 0.001
        )

        let session = try transaction.run(request(), policy: Policy())
        #expect(session.status == .active)
        #expect(delay.waits.count >= 2)
        #expect(flag.state == .on)
    }

    @Test func endPersistsThenClearsLogsAndRequestsSleepAfterUnlock() throws {
        let values = activeFixture(lid: .closed, deskMode: nil)
        let events = FakeEndingEventSink()
        let ack = FakeAckWaiter(acknowledges: true)
        let transaction = endTransaction(
            store: values.store, clock: values.clock, sensors: values.sensors,
            flag: values.flag, sleep: values.sleep, events: events, ackWaiter: ack
        )

        let result = try transaction.run(
            generation: values.record.generation, reason: .deadline, sleepPolicy: .auto)

        #expect(result == .ended(sleep: .requested, sleepRequestError: nil))
        #expect(values.flag.state == .off)
        #expect(values.sleep.requests.count == 1)
        #expect(try values.store.loadRecord() == .missing)
        #expect(try values.store.readLog(limit: 1).first?.reasonCode == "deadline")
        #expect(try values.store.readLog(limit: 1).first?.sleep == .requested)
        #expect(events.events.count == 1)
        #expect(events.events[0].needAck)
        #expect(events.events[0].sleepExpected)
        #expect(ack.waits.count == 1)
        #expect(ack.waits[0].1 == EndingPolicy.endingAckBudget)
    }

    @Test func urgentEndsWaitOneSecondForTheAck() throws {
        for reason in [StopReason.thermalCritical, .shutdown, .failsafeRecovery] {
            let values = activeFixture(lid: .open, deskMode: nil)
            let ack = FakeAckWaiter(acknowledges: true)
            let transaction = endTransaction(
                store: values.store, clock: values.clock, sensors: values.sensors,
                flag: values.flag, sleep: values.sleep, events: FakeEndingEventSink(),
                ackWaiter: ack)
            _ = try transaction.run(reason: reason, sleepPolicy: .auto)
            #expect(ack.waits.map(\.1) == [EndingPolicy.urgentAckBudget], "\(reason)")
        }
    }

    @Test func failsafeStampIsWrittenOnlyIntoAnExistingRunDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("roost-stamp-\(UUID().uuidString)")
        let layout = MachineLayout(root: root)
        let store = FileStore(layout: layout)
        let stamp = FailsafeStamp(epoch: 1_795_977_658, action: "no_record", exitCode: 0)
        #expect(try store.writeFailsafeStamp(stamp) == false)
        #expect(!FileManager.default.fileExists(atPath: layout.runDirectoryURL.path))
        try store.ensureDirectories()
        #expect(try store.writeFailsafeStamp(stamp) == true)
        #expect(store.readFailsafeStamp() == stamp)
        let attributes = try FileManager.default.attributesOfItem(
            atPath: layout.failsafeStampURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o644)
        #expect(FailsafeAction.notTriggered.wireName == "not_triggered")
    }

    @Test func endUsesFallbackAfterMissingAckAndRecordsDeskSkip() throws {
        let values = activeFixture(lid: .closed, deskMode: true)
        let notifier = FakeNotifier()
        let delay = FakeTransactionDelay()
        let events = FakeEndingEventSink()
        let transaction = endTransaction(
            store: values.store, clock: values.clock, sensors: values.sensors,
            flag: values.flag, sleep: values.sleep, notifier: notifier,
            events: events, ackWaiter: FakeAckWaiter(), delay: delay
        )

        let result = try transaction.run(reason: .stopped(.cli), sleepPolicy: .auto)

        #expect(result == .ended(sleep: .skippedDesk, sleepRequestError: nil))
        #expect(notifier.notifications.count == 1)
        #expect(notifier.notifications[0].title == "Roost is off")
        #expect(events.events.first?.reasonCode == "stopped")
        #expect(events.events.first?.sleepExpected == false)
        #expect(notifier.notifications[0].body.contains("Normal sleep is back."))
        #expect(!notifier.notifications[0].body.contains("Sleeping now."))
        #expect(delay.waits == [1])
        #expect(values.sleep.requests.isEmpty)
        #expect(try values.store.readLog(limit: 1).first?.sleep == .skippedDesk)
    }

    @Test func endingEventSleepExpectationUsesFreshOpenLidReadings() throws {
        let values = activeFixture(lid: .open, deskMode: nil)
        let events = FakeEndingEventSink()
        let transaction = endTransaction(
            store: values.store, clock: values.clock, sensors: values.sensors,
            flag: values.flag, sleep: values.sleep, events: events,
            ackWaiter: FakeAckWaiter(acknowledges: true))

        _ = try transaction.run(reason: .deadline, sleepPolicy: .auto)
        #expect(events.events.first?.sleepExpected == false)
    }

    @Test func clearFailureKeepsEndingRecordAndRetryDoesNotDuplicateHistory() throws {
        let values = activeFixture(lid: .closed, deskMode: false)
        values.flag.offWriteError = FlagWriteError("pmset failed")
        let transaction = endTransaction(
            store: values.store, clock: values.clock, sensors: values.sensors,
            flag: values.flag, sleep: values.sleep
        )

        #expect(try transaction.run(reason: .deadline, sleepPolicy: .auto) == .clearFailed)
        #expect(values.flag.writeAttempts.filter { $0 == .off }.count == 3)
        guard case .valid(let ending) = try values.store.loadRecord() else {
            Issue.record("clear failure must preserve the record")
            return
        }
        #expect(ending.status == .ending)
        #expect(ending.reasonCode == "deadline")
        #expect(try values.store.readLog(limit: -1).isEmpty)

        values.flag.offWriteError = nil
        let retry = try transaction.run(
            generation: ending.generation, reason: .uninstall, sleepPolicy: .never)
        #expect(retry == .ended(sleep: .requested, sleepRequestError: nil))
        #expect(try values.store.readLog(limit: -1).count == 1)
        #expect(try values.store.readLog(limit: 1).first?.reasonCode == "deadline")
        #expect(values.sleep.requests.count == 1)
    }

    @Test func endIsGenerationFencedAndEndedRecordDoesNothing() throws {
        let values = activeFixture(lid: .closed, deskMode: false)
        let transaction = endTransaction(
            store: values.store, clock: values.clock, sensors: values.sensors,
            flag: values.flag, sleep: values.sleep
        )
        #expect(
            try transaction.run(
                generation: values.record.generation + 1, reason: .deadline,
                sleepPolicy: .auto) == .staleGeneration)
        #expect(values.flag.writeHistory.isEmpty)

        var ended = values.record
        ended.status = .ended
        ended.sleep = .requested
        try values.store.saveRecord(ended)
        #expect(try transaction.run(reason: .deadline, sleepPolicy: .auto) == .alreadyEnded)
        #expect(try values.store.loadRecord() == .missing)
        #expect(values.sleep.requests.isEmpty)
    }

    @Test func recoveryCoversNoRecordForeignRecordActiveEndingArmingAndEndedCases() throws {
        do {
            let store = FakeStore()
            let flag = FakeFlag(.off)
            let recovery = recovery(store: store, flag: flag, readings: readings(flag: .off))
            #expect(try recovery.run().action == .idle)

            flag.set(.on)
            #expect(try recovery.run().action == .problem(.foreignFlag))
            #expect(flag.writeHistory == [.on])
        }

        do {
            let values = activeFixture(lid: .closed, deskMode: nil)
            let recovery = recovery(
                store: values.store, flag: values.flag,
                readings: readings(lid: .closed, deskMode: nil, flag: .on)
            )
            guard case .resumed(let resumed) = try recovery.run().action else {
                Issue.record("active same-boot record with flag on should resume")
                return
            }
            #expect(resumed.id == values.record.id)
            #expect(values.store.sessions.isEmpty)
        }

        do {
            let values = activeFixture(lid: .closed, deskMode: nil, status: .ending)
            var ending = values.record
            ending.status = .ending
            ending.reasonCode = "deadline"
            ending.reason = Copy.stopReason(.deadline)
            ending.sleepPolicy = .auto
            try values.store.saveRecord(ending)
            let recovery = recovery(
                store: values.store, flag: values.flag,
                readings: readings(lid: .closed, deskMode: nil, flag: .on),
                clock: values.clock, sensors: values.sensors, sleep: values.sleep
            )
            let report = try recovery.run()
            #expect(report.action == .endAttempted)
            #expect(report.endResult == .ended(sleep: .requested, sleepRequestError: nil))
            #expect(try values.store.readLog(limit: 1).first?.reasonCode == "deadline")
        }

        do {
            let values = activeFixture(lid: .open, deskMode: nil, status: .arming)
            var arming = values.record
            arming.status = .arming
            try values.store.saveRecord(arming)
            let recovery = recovery(
                store: values.store, flag: values.flag,
                readings: readings(lid: .open, deskMode: nil, flag: .on)
            )
            #expect(try recovery.run().action == .startAborted)
            #expect(values.flag.state == .off)
            #expect(try values.store.loadRecord() == .missing)
            #expect(try values.store.readLog(limit: -1).isEmpty)
        }

        do {
            let values = activeFixture(lid: .closed, deskMode: nil)
            values.flag.set(.off)
            let recovery = recovery(
                store: values.store, flag: values.flag,
                readings: readings(lid: .closed, deskMode: nil, flag: .off),
                clock: values.clock, sensors: values.sensors, sleep: values.sleep
            )
            let report = try recovery.run()
            #expect(report.action == .endAttempted)
            #expect(try values.store.readLog(limit: 1).first?.reasonCode == "external_flag_change")
            #expect(values.sleep.requests.count == 1)
        }

        do {
            let values = activeFixture(lid: .closed, deskMode: false, status: .ended)
            var ended = values.record
            ended.status = .ended
            ended.sleep = .requested
            try values.store.saveRecord(ended)
            let recovery = recovery(
                store: values.store, flag: values.flag,
                readings: readings(lid: .closed, deskMode: false, flag: .on)
            )
            #expect(try recovery.run().action == .removedEndedRecord)
            #expect(values.flag.writeHistory.isEmpty)
            #expect(values.sleep.requests.isEmpty)
        }
    }

    @Test func recoveryBootScrubEndsOldBootSession() throws {
        let values = activeFixture(lid: .closed, deskMode: nil, bootID: "boot-old")
        values.sensors.readings = readings(
            lid: .closed, deskMode: nil, flag: .on, bootID: "boot-new")
        let recovery = recovery(
            store: values.store, flag: values.flag,
            readings: readings(lid: .closed, deskMode: nil, flag: .on, bootID: "boot-new"),
            clock: values.clock, sensors: values.sensors, sleep: values.sleep
        )
        let report = try recovery.run()
        #expect(report.action == .endAttempted)
        #expect(try values.store.readLog(limit: 1).first?.reasonCode == "rebooted")
        #expect(values.sleep.requests.count == 1)
    }

    @Test func failsafeDoesNotActForFreshHeartbeatOrResponsiveDaemon() throws {
        let values = activeFixture(lid: .closed, deskMode: false)
        try values.store.writeHeartbeat(
            Heartbeat(
                pid: 50, bootID: "boot-1", wallEpoch: startDate.timeIntervalSince1970,
                continuous: 100, generation: values.record.generation)
        )
        let probe = FakeDaemonStatusProbe(responsive: true)
        let control = FakeServiceControl()
        let failsafe = failsafe(values, probe: probe, control: control)
        #expect(failsafe.run().action == .notTriggered)
        #expect(probe.probeTimeouts.isEmpty)
        #expect(control.kickstartCount == 0)

        try values.store.writeHeartbeat(
            Heartbeat(
                pid: 50, bootID: "boot-1", wallEpoch: startDate.timeIntervalSince1970 - 91,
                continuous: 9, generation: values.record.generation)
        )
        #expect(failsafe.run().action == .notTriggered)
        #expect(probe.probeTimeouts == [2])
        #expect(values.flag.writeHistory.isEmpty)
    }

    @Test func failsafeActsOnStaleUnresponsiveDeadlineBootChangeAndForce() throws {
        do {
            let values = activeFixture(lid: .closed, deskMode: nil)
            try values.store.writeHeartbeat(
                Heartbeat(
                    pid: 50, bootID: "boot-1", wallEpoch: startDate.timeIntervalSince1970 - 91,
                    continuous: 9, generation: values.record.generation)
            )
            let control = FakeServiceControl()
            let result = failsafe(values, probe: FakeDaemonStatusProbe(), control: control).run()
            #expect(result.action == .ended)
            #expect(result.exitCode == 0)
            #expect(try values.store.readLog(limit: 1).first?.reasonCode == "failsafe_recovery")
            #expect(control.kickstartCount == 1)
        }

        do {
            let values = activeFixture(lid: .open, deskMode: false, deadline: 100)
            values.clock.advance(161)
            let result = failsafe(
                values, probe: FakeDaemonStatusProbe(responsive: true),
                control: FakeServiceControl()
            ).run()
            #expect(result.action == .ended)
            #expect(try values.store.readLog(limit: 1).first?.reasonCode == "failsafe_recovery")
            #expect(values.sleep.requests.isEmpty)
        }

        do {
            let values = activeFixture(lid: .closed, deskMode: nil, bootID: "boot-old")
            values.sensors.readings = readings(
                lid: .closed, deskMode: nil, flag: .on, bootID: "boot-new")
            let result = failsafe(
                values, probe: FakeDaemonStatusProbe(), control: FakeServiceControl()
            ).run()
            #expect(result.action == .ended)
            #expect(try values.store.readLog(limit: 1).first?.reasonCode == "failsafe_recovery")
        }

        do {
            let values = activeFixture(lid: .closed, deskMode: nil)
            let result = failsafe(
                values, probe: FakeDaemonStatusProbe(responsive: true),
                control: FakeServiceControl()
            ).run(force: true, reason: .uninstall)
            #expect(result.action == .ended)
            #expect(result.exitCode == 0)
            #expect(try values.store.readLog(limit: 1).first?.reasonCode == "uninstall")
            #expect(try values.store.readLog(limit: 1).first?.sleep == .skippedPolicy)
            #expect(values.sleep.requests.isEmpty)
        }
    }

    @Test func failsafeNeverTouchesAnUnownedFlagAndKillsHungDaemonForLock() throws {
        do {
            let store = FakeStore()
            let flag = FakeFlag(.on)
            let report = failsafe(
                store: store,
                clock: FakeClock(wall: startDate, continuous: 100),
                sensors: FakeSensors(readings(flag: .on)),
                flag: flag,
                sleep: FakeSleep(),
                probe: FakeDaemonStatusProbe(),
                control: FakeServiceControl()
            ).run(force: true)
            #expect(report.action == .foreignFlag)
            #expect(report.exitCode == 0)
            #expect(flag.writeHistory.isEmpty)
            #expect(flag.state == .on)
        }

        do {
            let values = activeFixture(lid: .open, deskMode: false)
            values.store.lockHeld = true
            let control = FakeServiceControl()
            control.onKill = { values.store.lockHeld = false }
            let failsafe = failsafe(
                values, probe: FakeDaemonStatusProbe(), control: control, lockTimeout: 0.01
            )
            let report = failsafe.run(force: true)
            #expect(report.action == .ended)
            #expect(control.killCount == 1)
            #expect(control.kickstartCount == 1)
        }
    }

    @Test func sleepOutcomesCoverEveryPolicyAndSensorCase() {
        #expect(
            EndTransaction.sleepOutcome(policy: .never, readings: readings(lid: .closed))
                == .skippedPolicy)
        #expect(
            EndTransaction.sleepOutcome(policy: .now, readings: readings(lid: .open)) == .requested)
        #expect(
            EndTransaction.sleepOutcome(policy: .auto, readings: readings(lid: .open))
                == .skippedLidOpen)
        #expect(
            EndTransaction.sleepOutcome(policy: .auto, readings: readings(lid: .unknown))
                == .skippedLidUnknown)
        #expect(
            EndTransaction.sleepOutcome(
                policy: .auto, readings: readings(lid: .closed, deskMode: true)) == .skippedDesk)
        #expect(
            EndTransaction.sleepOutcome(
                policy: .auto, readings: readings(lid: .closed, deskMode: false)) == .requested)
        #expect(
            EndTransaction.sleepOutcome(
                policy: .auto, readings: readings(lid: .closed, deskMode: nil)) == .requested)
    }

    @Test func sleepRetryConfirmsWillSleepAndRecordsWakeTime() throws {
        let values = activeFixture(lid: .closed, deskMode: nil)
        let transaction = endTransaction(
            store: values.store, clock: values.clock, sensors: values.sensors,
            flag: values.flag, sleep: values.sleep, ackWaiter: FakeAckWaiter(acknowledges: true)
        )
        #expect(
            try transaction.run(reason: .deadline, sleepPolicy: .auto)
                == .ended(sleep: .requested, sleepRequestError: nil))
        var ended = values.record
        ended.status = .ended
        ended.sleep = .requested
        let controller = SleepRetryController(
            store: values.store, clock: values.clock, sensors: values.sensors, sleep: values.sleep)
        controller.begin(record: ended, initialRequestSucceeded: true)
        values.clock.advance(5)
        #expect(try controller.tick() == .waiting)
        #expect(values.sleep.requests.count == 2)

        values.sleep.emitWillSleep()
        try controller.willSleep()
        #expect(try values.store.readLog(limit: 1).first?.sleep == .confirmed)
        values.sleep.uuid = "woke"
        try controller.hasPoweredOn()
        #expect(try values.store.readLog(limit: 1).first?.wokeAt != nil)
        #expect(try values.store.readLog(limit: 1).first?.sleep == .confirmed)
    }

    @Test func sleepRetryMarksFailedOnlyAfterAllAttemptsFail() throws {
        let values = activeFixture(lid: .closed, deskMode: false)
        values.sleep.requestError = SleepRequestError("sleep unavailable")
        let transaction = endTransaction(
            store: values.store, clock: values.clock, sensors: values.sensors,
            flag: values.flag, sleep: values.sleep, ackWaiter: FakeAckWaiter(acknowledges: true)
        )
        guard
            case .ended(sleep: .requested, sleepRequestError: .some) = try transaction.run(
                reason: .deadline, sleepPolicy: .auto
            )
        else {
            Issue.record("expected the initial sleep request to fail")
            return
        }
        var ended = values.record
        ended.status = .ended
        ended.sleep = .requested
        let controller = SleepRetryController(
            store: values.store, clock: values.clock, sensors: values.sensors, sleep: values.sleep)
        controller.begin(record: ended, initialRequestSucceeded: false)
        values.clock.advance(5)
        #expect(try controller.tick() == .waiting)
        values.clock.advance(10)
        #expect(try controller.tick() == .waiting)
        values.clock.advance(15)
        #expect(try controller.tick() == .failed)
        #expect(try values.store.readLog(limit: 1).first?.sleep == .failed)
    }

    @Test func sleepRetryStopsRetryingIfLidOpens() throws {
        let values = activeFixture(lid: .closed, deskMode: false)
        let controller = SleepRetryController(
            store: values.store, clock: values.clock, sensors: values.sensors, sleep: values.sleep)
        var ended = values.record
        ended.status = .ended
        ended.sleep = .requested
        try values.store.appendLog(
            LogRow(record: ended, endedAt: startDate, reason: .deadline, sleep: .requested))
        controller.begin(record: ended, initialRequestSucceeded: true)
        values.sensors.readings = readings(lid: .open, deskMode: false, flag: .off)
        values.clock.advance(5)
        #expect(try controller.tick() == .stoppedBecauseLidOpened)
        #expect(values.sleep.requests.isEmpty)
        #expect(try values.store.readLog(limit: 1).first?.sleep == .requested)
    }

    private func request() -> PreflightRequest {
        PreflightRequest(
            duration: 60,
            floorPercent: 20,
            ownerUID: 501,
            origin: .cli,
            now: EngineTime(wall: startDate.addingTimeInterval(-99), continuous: 0),
            sessionID: "new-session"
        )
    }

    private func readings(
        batteryPercent: Int? = 80,
        onAC: Bool = true,
        lid: LidState = .unknown,
        deskMode: Bool? = nil,
        flag: FlagState = .on,
        bootID: String? = "boot-1"
    ) -> Readings {
        Readings(
            batteryPercent: batteryPercent,
            onAC: onAC,
            packTemperatureC: 30,
            lid: lid,
            thermal: .nominal,
            deskMode: deskMode,
            flag: flag,
            consoleUID: 501,
            bootID: bootID
        )
    }

    private func logRow(generation: UInt64) -> LogRow {
        LogRow(
            id: "old-\(generation)", generation: generation, origin: "cli",
            startedAt: RFC3339.string(from: startDate),
            endedAt: RFC3339.string(from: startDate.addingTimeInterval(30)), floorPercent: 20,
            bootID: "boot-1", reasonCode: "stopped", reason: Copy.stopReason(.stopped(.cli)),
            sleep: .skippedLidOpen)
    }

    private func activeFixture(
        lid: LidState,
        deskMode: Bool?,
        status: SessionStatus = .active,
        bootID: String? = "boot-1",
        deadline: TimeInterval = 200
    ) -> Fixture {
        let store = FakeStore()
        let flag = FakeFlag(.on)
        let clock = FakeClock(wall: startDate, continuous: 100)
        let sensorSource = FakeSensors(
            readings(lid: lid, deskMode: deskMode, flag: .on, bootID: bootID))
        let sleep = FakeSleep()
        let session = Session(
            id: "session-1", generation: 5, ownerUID: 501, origin: .cli,
            startedAt: startDate.addingTimeInterval(-100), startedContinuous: 0,
            deadlineContinuous: deadline, maximumDeadlineContinuous: 10_000,
            endsAt: startDate.addingTimeInterval(deadline), floorPercent: 20,
            status: status, bootID: bootID)
        let record = SessionRecord(session: session)
        try! store.saveRecord(record)
        return Fixture(
            store: store, flag: flag, clock: clock, sensors: sensorSource,
            sleep: sleep, record: record)
    }

    private func startTransaction(
        store: FakeStore, clock: FakeClock, sensors: FakeSensors, flag: FakeFlag
    ) -> StartTransaction {
        StartTransaction(
            store: store, clock: clock, sensors: sensors, flag: flag,
            delay: NoTransactionDelay(), flagTimeout: 0.01, pollInterval: 0.001)
    }

    private func endTransaction(
        store: FakeStore,
        clock: FakeClock,
        sensors: FakeSensors,
        flag: FakeFlag,
        sleep: FakeSleep,
        notifier: FakeNotifier? = nil,
        events: FakeEndingEventSink = FakeEndingEventSink(),
        ackWaiter: FakeAckWaiter = FakeAckWaiter(),
        delay: FakeTransactionDelay = FakeTransactionDelay()
    ) -> EndTransaction {
        EndTransaction(
            store: store, clock: clock, sensors: sensors, flag: flag, sleep: sleep,
            notifier: notifier, events: events, ackWaiter: ackWaiter, delay: delay,
            flagTimeout: 0.01, pollInterval: 0.001)
    }

    private func recovery(
        store: FakeStore,
        flag: FakeFlag,
        readings: Readings,
        clock: FakeClock? = nil,
        sensors: FakeSensors? = nil,
        sleep: FakeSleep? = nil
    ) -> Recovery {
        let usedClock = clock ?? FakeClock(wall: startDate, continuous: 100)
        let usedSensors = sensors ?? FakeSensors(readings)
        let usedSleep = sleep ?? FakeSleep()
        return Recovery(
            store: store, sensors: usedSensors, flag: flag,
            endTransaction: endTransaction(
                store: store, clock: usedClock, sensors: usedSensors, flag: flag, sleep: usedSleep),
            delay: NoTransactionDelay(), flagTimeout: 0.01, pollInterval: 0.001)
    }

    private func failsafe(
        _ fixture: Fixture,
        probe: FakeDaemonStatusProbe,
        control: FakeServiceControl,
        lockTimeout: TimeInterval = 0.01
    ) -> Failsafe {
        failsafe(
            store: fixture.store, clock: fixture.clock, sensors: fixture.sensors,
            flag: fixture.flag, sleep: fixture.sleep, probe: probe, control: control,
            lockTimeout: lockTimeout)
    }

    private func failsafe(
        store: FakeStore,
        clock: FakeClock,
        sensors: FakeSensors,
        flag: FakeFlag,
        sleep: FakeSleep,
        probe: FakeDaemonStatusProbe,
        control: FakeServiceControl,
        lockTimeout: TimeInterval = 0.01
    ) -> Failsafe {
        Failsafe(
            store: store, clock: clock, sensors: sensors, flag: flag,
            endTransaction: endTransaction(
                store: store, clock: clock, sensors: sensors, flag: flag, sleep: sleep),
            statusProbe: probe, serviceControl: control, lockTimeout: lockTimeout)
    }

    private struct Fixture {
        var store: FakeStore
        var flag: FakeFlag
        var clock: FakeClock
        var sensors: FakeSensors
        var sleep: FakeSleep
        var record: SessionRecord
    }
}
