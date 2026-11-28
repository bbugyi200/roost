import Foundation
import RoostCore
import RoostIPC
import RoostTestSupport
import Testing

@testable import RoostService

struct RoostServiceTests {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func productionLayoutUsesMachinePathsAndLabels() {
        let layout = MachineLayout.production
        #expect(layout.recordURL.path == "/var/db/roost/session.json")
        #expect(layout.heartbeatURL.path == "/var/db/roost/heartbeat")
        #expect(layout.logURL.path == "/var/db/roost/log.jsonl")
        #expect(layout.rotatedLogURL.path == "/var/db/roost/log.jsonl.1")
        #expect(layout.lockURL.path == "/var/db/roost/lock")
        #expect(layout.statusURL.path == "/var/run/roost/status")
        #expect(layout.socketURL.path == "/var/run/roost/roostd.sock")
        #expect(layout.policyURL.path == "/Library/Application Support/Roost/policy.json")
        #expect(layout.cliBinaryURL.path == "/usr/local/bin/roost")
        #expect(layout.daemonBinaryURL.path == "/usr/local/libexec/roost/roostd")
        #expect(MachineLayout.roostdLabel == "com.bbugyi.roostd")
        #expect(MachineLayout.failsafeLabel == "com.bbugyi.roost-failsafe")
        #expect(RoostService.logRotationBytes == 1_048_576)
    }

    @Test func sessionRecordAndLogRoundTrip() throws {
        try withTempStore { store, _ in
            let session = sampleSession()
            let record = SessionRecord(
                session: session, reason: .deadline, sleepPolicy: .auto, sleep: .requested)
            try store.saveRecord(record)
            guard case .valid(let loaded) = try store.loadRecord() else {
                Issue.record("expected a valid record")
                return
            }
            #expect(loaded == record)
            #expect(loaded.makeSession() == session)
            #expect(loaded.reasonCode == "deadline")
            #expect(loaded.origin == "ssh{athena}")
            #expect(loaded.schemaVersion == 1)

            let row = LogRow(
                record: record, endedAt: startDate.addingTimeInterval(3600), reason: .deadline,
                sleep: .confirmed)
            try store.appendLog(row)
            let newest = try store.readLog(limit: 10)
            #expect(newest == [row])
            try store.updateNewestLog {
                $0.wokeAt = RFC3339.string(from: startDate.addingTimeInterval(3610))
            }
            #expect(try store.readLog(limit: 1).first?.wokeAt != nil)
            try store.deleteRecord()
            #expect(try store.loadRecord() == .missing)
        }
    }

    @Test func heartbeatRoundTrip() throws {
        try withTempStore { store, _ in
            let heartbeat = Heartbeat(
                pid: 4242, bootID: "boot-1", wallEpoch: 1_800_000_000, continuous: 12.5,
                generation: 3)
            try store.writeHeartbeat(heartbeat)
            #expect(try store.readHeartbeat() == .valid(heartbeat))
        }
    }

    @Test func policyRoundTripClampsAndMissingYieldsDefaults() throws {
        try withTempRoot { root in
            let layout = MachineLayout(root: root)
            try FileManager.default.createDirectory(
                at: layout.policyDirectoryURL, withIntermediateDirectories: true)
            let missing = PolicyFile.load(from: layout.policyURL)
            #expect(missing.missing)
            #expect(missing.ownerUID == nil)
            #expect(missing.problemCode == "policy_missing")
            #expect(missing.policy.maxDuration == 8 * 3600)
            #expect(missing.policy.minFloor == 10)

            let oversized = PolicyFile(
                maxDurationSeconds: 100_000, minFloorPercent: 1, ownerUID: 501)
            try oversized.encoded().write(to: layout.policyURL)
            let loaded = PolicyFile.load(from: layout.policyURL)
            #expect(!loaded.missing)
            #expect(loaded.ownerUID == 501)
            #expect(loaded.policy.maxDuration == 24 * 3600)
            #expect(loaded.policy.minFloor == 5)

            try Data("not-json".utf8).write(to: layout.policyURL)
            let unreadable = PolicyFile.load(from: layout.policyURL)
            #expect(unreadable.missing)
            #expect(unreadable.ownerUID == nil)
            #expect(unreadable.problemCode == "policy_missing")
        }
    }

    @Test func leftoverTempFileIsIgnoredOnLoad() throws {
        try withTempStore { store, root in
            let record = SessionRecord(session: sampleSession())
            try store.saveRecord(record)
            let temp = MachineLayout(root: root).recordURL.deletingLastPathComponent()
                .appendingPathComponent(".session.json.tmp-crash")
            try Data("garbage".utf8).write(to: temp)
            guard case .valid(let loaded) = try store.loadRecord() else {
                Issue.record("valid record should survive a leftover temp")
                return
            }
            #expect(loaded.id == record.id)
        }
    }

    @Test func corruptRecordIsPreservedAndReported() throws {
        try withTempStore { store, root in
            let url = MachineLayout(root: root).recordURL
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{not a record}".utf8).write(to: url)
            guard case .corrupt(let preserved) = try store.loadRecord() else {
                Issue.record("expected corrupt record load")
                return
            }
            #expect(preserved.lastPathComponent.hasPrefix("session.json.corrupt-"))
            #expect(FileManager.default.fileExists(atPath: preserved.path))
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func logRotatesAtTheBoundaryAndReadsNewestFirstAcrossFiles() throws {
        try withTempStore(logRotationBytes: 1) { store, root in
            let first = logRow(id: "a", generation: 1, endedOffset: 10)
            let second = logRow(id: "b", generation: 2, endedOffset: 20)
            try store.appendLog(first)
            let layout = MachineLayout(root: root)
            let sizeAfterFirst = try layout.logURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
            #expect((sizeAfterFirst ?? 0) >= 1)
            try store.appendLog(second)

            #expect(FileManager.default.fileExists(atPath: layout.rotatedLogURL.path))
            #expect(try store.readLog(limit: 10) == [second, first])
            #expect(try store.readLog(limit: 1) == [second])
        }
    }

    @Test func lockTimesOutWhileHeldAndSucceedsAfterRelease() throws {
        try withTempStore { store, _ in
            let started = DispatchSemaphore(value: 0)
            let hold = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                do {
                    try store.withLock(timeout: 5) {
                        started.signal()
                        hold.wait()
                    }
                } catch {
                    Issue.record("holder failed: \(error)")
                }
                finished.signal()
            }
            #expect(started.wait(timeout: .now() + 2) == .success)
            #expect(throws: StoreError.lockTimeout) {
                try store.withLock(timeout: 0.2) {}
            }
            hold.signal()
            #expect(finished.wait(timeout: .now() + 2) == .success)
            try store.withLock(timeout: 1) {
                try store.writeStatus(.off)
            }
        }
    }

    @Test func statusLineFormatsRoundTrip() throws {
        #expect(StatusLine.off.wire == "off\n")
        #expect(StatusLine.parse("off\n") == .off)
        #expect(StatusLine.parse("off") == .off)
        let on = StatusLine.on(remainingSeconds: 90, endsAtEpoch: 1_800_000_090, kind: .normal)
        #expect(on.wire == "on 90 1800000090 normal\n")
        #expect(StatusLine.parse(on.wire) == on)
        #expect(
            StatusLine.parse("on 12 1800000012 ending")
                == .on(remainingSeconds: 12, endsAtEpoch: 1_800_000_012, kind: .ending))
        #expect(
            StatusLine.parse("on 1 1800000001 problem")
                == .on(remainingSeconds: 1, endsAtEpoch: 1_800_000_001, kind: .problem))
        #expect(StatusLine.parse("on nope") == nil)

        try withTempStore { store, _ in
            try store.writeStatus(on)
            #expect(try store.readStatus() == on)
            try store.writeStatus(.off)
            #expect(try store.readStatus() == .off)
        }
    }

    @Test func everyStopReasonMapsToAReasonCode() {
        let cases: [(StopReason, ReasonCode)] = [
            (.deadline, .deadline),
            (.batteryFloor(20), .batteryFloor),
            (.batteryUnreadable, .batteryUnreadable),
            (.thermalCritical, .thermalCritical),
            (.thermalSerious, .thermalSerious),
            (.batteryTooHot(43.2), .batteryTooHot),
            (.stopped(.cli), .stopped),
            (.rebooted, .rebooted),
            (.shutdown, .shutdown),
            (.logout, .logout),
            (.externalFlagChange, .externalFlagChange),
            (.flagStateUnknown, .flagStateUnknown),
            (.failsafeRecovery, .failsafeRecovery),
            (.uninstall, .uninstall),
        ]
        for (reason, code) in cases {
            #expect(ReasonCode(reason) == code)
            #expect(reason.reasonCode == code)
        }
        #expect(ReasonCode.allCases.count == 14)
    }

    @Test func systemClockContinuousTimeAdvances() {
        let clock: any SessionClock = SystemClock()
        let first = clock.now()
        Thread.sleep(forTimeInterval: 0.05)
        let second = clock.now()
        #expect(second.continuous >= first.continuous)
        #expect(second.wall >= first.wall.addingTimeInterval(-1))
    }

    @Test func fakesConformAndInjectFaults() throws {
        let clock: any SessionClock = FakeClock()
        let sensors = FakeSensors(Readings(batteryPercent: 80, flag: .off))
        let changes = Counter()
        sensors.setOnChange { changes.value += 1 }
        sensors.readings = Readings(batteryPercent: 70, flag: .off)
        #expect(sensors.read().batteryPercent == 70)
        #expect(changes.value == 1)

        let flag = FakeFlag(.off)
        flag.lagReadsAfterWrite = 2
        try flag.write(true)
        #expect(flag.read() == .off)
        #expect(flag.read() == .off)
        #expect(flag.read() == .on)
        flag.writeError = FlagWriteError("denied")
        #expect(throws: FlagWriteError.self) { try flag.write(false) }

        let sleep = FakeSleep()
        sleep.requestError = SleepRequestError("nope")
        #expect(throws: SleepRequestError.self) { try sleep.requestSleep() }
        sleep.requestError = nil
        let willSleep = Counter()
        sleep.setOnWillSleep { willSleep.value += 1 }
        sleep.emitWillSleep()
        #expect(willSleep.value == 1)

        let store = FakeStore()
        store.lockHeld = true
        #expect(throws: StoreError.lockTimeout) {
            try store.withLock(timeout: 1) {}
        }
        store.lockHeld = false
        try store.withLock(timeout: 1) {
            try store.saveRecord(SessionRecord(session: sampleSession()))
        }
        guard case .valid = try store.loadRecord() else {
            Issue.record("fake store should keep the record")
            return
        }

        let notifier: any FallbackNotifier = FakeNotifier()
        notifier.post(title: "t", body: "b", uid: 501)
        let control = FakeServiceControl()
        control.killDaemon()
        control.kickstartDaemon()
        #expect(control.killCount == 1)
        #expect(control.kickstartCount == 1)
        let resolver = FakeHostResolver(["10.0.0.1": "athena"])
        #expect(resolver.resolve("10.0.0.1") == "athena")
        #expect(resolver.resolve("10.0.0.2") == "10.0.0.2")
        let ssh = FakeSSHSessions([SSHSessionSnapshot(host: "athena", count: 2)])
        #expect(ssh.sessions().first?.host == "athena")
        let display = FakeDisplaySleeper()
        display.displaySleepNow()
        #expect(display.calls == 1)
        let logger: any ServiceLogger = FakeLogger()
        logger.info("hello")
        _ = clock.now()
    }

    @Test func fileModesMatchLayout() throws {
        try withTempStore { store, root in
            try store.saveRecord(SessionRecord(session: sampleSession()))
            try store.writeHeartbeat(
                Heartbeat(
                    pid: 1, bootID: "b", wallEpoch: 1, continuous: 1, generation: 1))
            try store.writeStatus(.off)
            try store.withLock(timeout: 1) {}
            let layout = MachineLayout(root: root)
            #expect(posixMode(layout.recordURL) == Int16(MachineLayout.recordMode))
            #expect(posixMode(layout.heartbeatURL) == Int16(MachineLayout.heartbeatMode))
            #expect(posixMode(layout.statusURL) == Int16(MachineLayout.statusMode))
            #expect(posixMode(layout.lockURL) == Int16(MachineLayout.lockMode))
        }
    }

    private func sampleSession() -> Session {
        Session(
            id: "sess-1",
            generation: 4,
            ownerUID: 501,
            origin: .ssh("athena"),
            startedAt: startDate,
            startedContinuous: 100,
            deadlineContinuous: 3700,
            maximumDeadlineContinuous: 28_900,
            endsAt: startDate.addingTimeInterval(3600),
            floorPercent: 20,
            status: .active,
            bootID: "boot-1"
        )
    }

    private func logRow(id: String, generation: UInt64, endedOffset: TimeInterval) -> LogRow {
        LogRow(
            id: id, generation: generation, origin: "cli",
            startedAt: RFC3339.string(from: startDate),
            endedAt: RFC3339.string(from: startDate.addingTimeInterval(endedOffset)),
            floorPercent: 20, bootID: "boot-1", reasonCode: "deadline",
            reason: Copy.stopReason(.deadline), sleep: .skippedLidOpen)
    }

    private func withTempRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "roost-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func withTempStore(
        logRotationBytes: Int = RoostService.logRotationBytes,
        _ body: (FileStore, URL) throws -> Void
    ) throws {
        try withTempRoot { root in
            try body(FileStore(root: root, logRotationBytes: logRotationBytes), root)
        }
    }

    private func posixMode(_ url: URL) -> Int16 {
        let value =
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
            as? NSNumber)?.intValue ?? -1
        return Int16(value)
    }
}

private final class Counter: @unchecked Sendable {
    var value = 0
}
