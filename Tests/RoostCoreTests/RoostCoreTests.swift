import Foundation
import RoostTestSupport
import Testing

@testable import RoostCore

struct RoostCoreTests {
    private let startDate = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [
        ("45m", 2700.0),
        ("2h", 7200.0),
        ("2h30m", 9000.0),
        ("1h 30m", 5400.0),
        ("90m", 5400.0),
        ("1.5h", 5400.0),
    ])
    func parsesDurations(input: String, expected: TimeInterval) throws {
        #expect(try DurationParser.parse(input) == expected)
    }

    @Test func parsesUntilInInjectedTimezoneAndChoosesNextOccurrence() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = ISO8601DateFormatter().date(from: "2026-11-27T16:00:00Z")!
        #expect(try DurationParser.parse("until 17:30", now: now, calendar: calendar) == 5400)
        #expect(try DurationParser.parse("until 5:30pm", now: now, calendar: calendar) == 5400)
        #expect(try DurationParser.parse("until 4pm", now: now, calendar: calendar) == 24 * 60 * 60)
        #expect(try DurationParser.parse("until 5pm", now: now, calendar: calendar) == 3600)
    }

    @Test(arguments: ["", "1m blah", "25:00", "until 12:99", "0m"])
    func rejectsInvalidDurations(_ input: String) {
        #expect(throws: (any Error).self) { try DurationParser.parse(input) }
    }

    @Test(arguments: [("30", 30), ("30%", 30), ("0", 0), ("100%", 100)])
    func parsesFloor(input: String, expected: Int) throws {
        #expect(try FloorParser.parse(input) == expected)
    }

    @Test func formatSupportsTerminalAndCountdownForms() {
        #expect(Format.durationWords(102 * 60) == "1h 42m")
        #expect(Format.durationWords(42 * 60) == "42m")
        #expect(Format.spokenDuration(60) == "1 minute")
        #expect(Format.spokenDuration(600) == "10 minutes")
        #expect(Format.spokenDuration(65 * 60) == "1 hour 5 minutes")
        #expect(Format.spokenDuration(6130) == "1 hour 42 minutes")
        #expect(Format.countdown(102 * 60) == "1:42")
        #expect(Format.countdown(42 * 60) == "42m")
        #expect(Format.countdown(6130, includeSeconds: true) == "1:42:10")
        let afternoon = ISO8601DateFormatter().date(from: "2026-11-27T16:32:00Z")!
        #expect(
            Format.clock(
                afternoon, locale: Locale(identifier: "en_US"),
                timeZone: TimeZone(secondsFromGMT: 0)!
            ).contains("PM"))
    }

    @Test func configParsesSubsetCommentsHooksAndSources() throws {
        let config = try Config.parse(
            """
            default_duration = "2h30m" # comment
            default_floor = 24
            max_duration = "12h"
            min_floor = 8
            warn_before = "15m"
            warn_floor_gap = 6
            thermal_stop = "critical"
            max_battery_temp_c = 42.5
            lid_close_sound = false

            [hooks]
            on_start = "echo # started"
            on_warn = ""
            on_stop = "say done"
            """, file: "roost.toml")

        #expect(config.defaultDuration == "2h30m")
        #expect(config.defaultFloor == 24)
        #expect(config.hooks.onStart == "echo # started")
        #expect(config.thermalStop == .critical)
        #expect(config.lidCloseSound == false)
        #expect(config.sources["default_floor"] == .file)
        let settings = try config.sessionSettings(
            overrides: SessionOverrides(duration: "45m", floorPercent: 30))
        #expect(settings.duration == 2700)
        #expect(settings.floorPercent == 30)
        #expect(settings.durationSource == .flag)
        #expect(settings.floorSource == .flag)
    }

    @Test func configReportsFileAndLineForUnknownKeysAndTypes() {
        #expect(throws: ConfigError.self) {
            try Config.parse("default_floor = \"20\"", file: "/tmp/roost.toml")
        }
        do {
            _ = try Config.parse("default_floor = 20\nunknown = true", file: "roost.toml")
            Issue.record("unknown key unexpectedly parsed")
        } catch let error as ConfigError {
            #expect(error.description == "roost.toml:2: unknown key `unknown`")
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        do {
            _ = try Config.parse("default_floor = 20\ndefault_floor = 21", file: "roost.toml")
            Issue.record("duplicate key unexpectedly parsed")
        } catch let error as ConfigError {
            #expect(error.description.contains("roost.toml:2: duplicate key"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func configPathHonorsEnvironmentOverride() {
        #expect(
            Config.defaultPath(
                environment: ["ROOST_CONFIG": "/tmp/custom.toml"], homeDirectory: "/home/test")
                == "/tmp/custom.toml")
        #expect(
            Config.defaultPath(environment: [:], homeDirectory: "/home/test")
                == "/home/test/.config/roost/config.toml")
    }

    @Test func sha256MatchesPublishedVectors() {
        #expect(
            SHA256.hash(Data())
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(
            SHA256.hash(Data("abc".utf8))
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(
            SHA256.hash(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    @Test func policyClampsRootOwnedHardBounds() {
        let policy = Policy(maxDuration: 48 * 3600, minFloor: 1).clamped()
        #expect(policy.maxDuration == 24 * 3600)
        #expect(policy.minFloor == 5)
    }

    @Test func preflightAppliesFloorOnlyOnBatteryAndReturnsTypedRefusals() throws {
        let now = EngineTime(wall: startDate, continuous: 100)
        let policy = Policy()
        let request = PreflightRequest(
            duration: 3600, floorPercent: 20, ownerUID: 501, origin: .cli, now: now)
        let pluggedIn = try Engine.preflight(
            request: request,
            readings: Readings(batteryPercent: 10, onAC: true, flag: .off),
            policy: policy,
            existing: nil
        ).get()
        #expect(pluggedIn.session.generation == 1)
        #expect(
            Engine.preflight(
                request: request,
                readings: Readings(batteryPercent: 20, onAC: false, flag: .off),
                policy: policy,
                existing: nil
            ) == .failure(.belowFloor(current: 20, floor: 20)))
        #expect(
            Engine.preflight(
                request: request,
                readings: Readings(batteryPercent: nil, onAC: false, flag: .off),
                policy: policy,
                existing: nil
            ) == .failure(.batteryUnreadable))
        #expect(
            Engine.preflight(
                request: PreflightRequest(
                    duration: 60, floorPercent: 4, ownerUID: 501, origin: .cli, now: now),
                readings: Readings(batteryPercent: 80, flag: .off),
                policy: policy,
                existing: nil
            ) == .failure(.floorOutOfRange(requested: 4, minimum: 10, maximum: 95)))
    }

    @Test func preflightRefusesForeignFlagActiveThermalAndDurationViolations() throws {
        let now = EngineTime(wall: startDate, continuous: 0)
        let request = PreflightRequest(
            duration: 3600, floorPercent: 20, ownerUID: 501, origin: .cli, now: now)
        let readings = Readings(batteryPercent: 80, flag: .off)
        #expect(
            Engine.preflight(
                request: request, readings: Readings(batteryPercent: 80, flag: .on),
                policy: Policy(), existing: nil) == .failure(.foreignFlag))
        #expect(
            Engine.preflight(
                request: request, readings: Readings(batteryPercent: 80, flag: .unknown),
                policy: Policy(), existing: nil) == .failure(.flagStateUnknown))
        let active = Session(
            id: "active", generation: 3, ownerUID: 501, origin: .cli, startedAt: now.wall,
            startedContinuous: 0, deadlineContinuous: 4000, maximumDeadlineContinuous: 10_000,
            endsAt: now.wall, floorPercent: 20, status: .active)
        #expect(
            Engine.preflight(
                request: request, readings: readings, policy: Policy(), existing: active)
                == .failure(.alreadyActive))
        #expect(
            Engine.preflight(
                request: request,
                readings: Readings(batteryPercent: 80, thermal: .serious, flag: .off),
                policy: Policy(), existing: nil)
                == .failure(.tooHot(thermal: .serious, packTemperatureC: nil, maximumC: 42)))
        #expect(
            Engine.preflight(
                request: request, readings: readings, policy: Policy(maxDuration: 1800),
                existing: nil) == .failure(.policyMaximum(requested: 3600, maximum: 1800)))
        #expect(
            Engine.preflight(
                request: PreflightRequest(
                    duration: 59, floorPercent: 20, ownerUID: 501, origin: .cli, now: now),
                readings: readings, policy: Policy(), existing: nil) == .failure(.durationTooShort))
    }

    @Test func preflightRejectsHotPackTemperature() {
        let now = EngineTime(wall: startDate, continuous: 0)
        let request = PreflightRequest(
            duration: 3600, floorPercent: 20, ownerUID: 501, origin: .cli, now: now)
        #expect(
            Engine.preflight(
                request: request,
                readings: Readings(batteryPercent: 80, packTemperatureC: 42, flag: .off),
                policy: Policy(),
                existing: nil
            ) == .failure(.tooHot(thermal: .unknown, packTemperatureC: 42, maximumC: 42)))
    }

    @Test func batteryFloorRequiresTwoReadingsAndEqualityTrips() throws {
        let (state, session) = try activeState(duration: 3600, floor: 20)
        let first = Engine.step(
            state: state, readings: activeReadings(battery: 20),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick)
        #expect(first.state.session?.status == .active)
        #expect(first.state.consecutiveFloorReadings == 1)
        let second = Engine.step(
            state: first.state, readings: activeReadings(battery: 19),
            now: EngineTime(wall: startDate, continuous: 2), event: .tick)
        #expect(second.state.session?.status == .ending)
        #expect(second.state.lastStopReason == .batteryFloor(20))
        #expect(second.actions.contains(.beginEnd(.batteryFloor(20), .auto)))
        #expect(session.generation == 1)
    }

    @Test func batteryFloorIsIgnoredOnACAndCounterResets() throws {
        let (state, _) = try activeState(duration: 3600, floor: 20)
        let first = Engine.step(
            state: state, readings: activeReadings(battery: 20),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick)
        let plugged = Engine.step(
            state: first.state, readings: activeReadings(battery: 10, ac: true),
            now: EngineTime(wall: startDate, continuous: 2), event: .tick)
        #expect(plugged.state.session?.status == .active)
        #expect(plugged.state.consecutiveFloorReadings == 0)
    }

    @Test func unreadableBatteryFailsClosedImmediatelyOnBattery() throws {
        let (state, _) = try activeState(duration: 3600, floor: 20)
        let result = Engine.step(
            state: state, readings: activeReadings(battery: nil),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick)
        #expect(result.state.lastStopReason == .batteryUnreadable)
        #expect(result.state.session?.status == .ending)
    }

    @Test func seriousThermalNeedsTwoMinutesAndCriticalIsImmediate() throws {
        let (state, _) = try activeState(duration: 3600, floor: 20)
        let first = Engine.step(
            state: state, readings: activeReadings(thermal: .serious),
            now: EngineTime(wall: startDate, continuous: 10), event: .tick)
        let notYet = Engine.step(
            state: first.state, readings: activeReadings(thermal: .serious),
            now: EngineTime(wall: startDate, continuous: 129), event: .tick)
        #expect(notYet.state.session?.status == .active)
        let afterTwoMinutes = Engine.step(
            state: notYet.state, readings: activeReadings(thermal: .serious),
            now: EngineTime(wall: startDate, continuous: 130), event: .tick)
        #expect(afterTwoMinutes.state.lastStopReason == .thermalSerious)
        let critical = Engine.step(
            state: state, readings: activeReadings(thermal: .critical),
            now: EngineTime(wall: startDate, continuous: 10), event: .tick)
        #expect(critical.state.lastStopReason == .thermalCritical)
    }

    @Test func packTemperatureStopsAfterTwoReadings() throws {
        let (state, _) = try activeState(duration: 3600, floor: 20)
        let first = Engine.step(
            state: state, readings: activeReadings(temperature: 42),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick)
        #expect(first.state.session?.status == .active)
        let second = Engine.step(
            state: first.state, readings: activeReadings(temperature: 42),
            now: EngineTime(wall: startDate, continuous: 2), event: .tick)
        #expect(second.state.session?.status == .ending)
        #expect(second.state.lastStopReason == .batteryTooHot(42))
    }

    @Test func deadlineUsesContinuousTimeAcrossWallClockJumps() throws {
        let (state, _) = try activeState(duration: 60, floor: 20)
        let before = Engine.step(
            state: state, readings: activeReadings(),
            now: EngineTime(wall: startDate.addingTimeInterval(-3600), continuous: 59), event: .tick
        )
        #expect(before.state.session?.status == .active)
        let due = Engine.step(
            state: before.state, readings: activeReadings(),
            now: EngineTime(wall: startDate.addingTimeInterval(-86400), continuous: 60),
            event: .tick)
        #expect(due.state.lastStopReason == .deadline)
    }

    @Test func extendIsAnchoredAtStartAndRearmsDeadlineWarning() throws {
        let policy = Policy(maxDuration: 900, warnBefore: 120)
        let (state, session) = try activeState(duration: 600, floor: 20, policy: policy)
        let warned = Engine.step(
            state: state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 500), event: .tick, policy: policy)
        #expect(warned.actions.contains(.warn(.deadline)))
        let extended = Engine.step(
            state: warned.state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 500),
            event: .extend(seconds: 400, generation: session.generation), policy: policy)
        #expect(extended.state.session?.deadlineContinuous == 900)
        #expect(extended.state.session?.deadlineWarningSent == false)
        let atCap = Engine.step(
            state: extended.state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 500),
            event: .extend(seconds: 10, generation: session.generation), policy: policy)
        #expect(atCap.state.session?.deadlineContinuous == 900)
        #expect(
            atCap.actions.contains { if case .refuse(.policyMaximum) = $0 { true } else { false } })
        let rearmed = Engine.step(
            state: extended.state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 800), event: .tick, policy: policy)
        #expect(rearmed.actions.contains(.warn(.deadline)))
    }

    @Test func floorWarningFiresOnceUntilThresholdIsRearmedByReadings() throws {
        let policy = Policy(warnBefore: 0, warnFloorGap: 5)
        let (state, _) = try activeState(duration: 3600, floor: 20, policy: policy)
        let warning = Engine.step(
            state: state, readings: activeReadings(battery: 25),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick, policy: policy)
        #expect(warning.actions.contains(.warn(.batteryFloor(current: 25, threshold: 20))))
        let repeated = Engine.step(
            state: warning.state, readings: activeReadings(battery: 24),
            now: EngineTime(wall: startDate, continuous: 2), event: .tick, policy: policy)
        #expect(
            !repeated.actions.contains { if case .warn(.batteryFloor) = $0 { true } else { false } }
        )
    }

    @Test func staleGenerationCannotExtendOrResurrectEndedSession() throws {
        let (state, session) = try activeState(duration: 60, floor: 20)
        let ending = Engine.step(
            state: state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 60), event: .tick)
        let ended = Engine.step(
            state: ending.state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 61),
            event: .endCompleted(generation: session.generation))
        #expect(ended.state.session?.status == .ended)
        let lateExtend = Engine.step(
            state: ended.state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 62),
            event: .extend(seconds: 300, generation: session.generation))
        #expect(lateExtend.actions == [.inactive])
        let oldPlan = SessionPlan(session: session)
        let lateArm = Engine.step(
            state: ended.state, readings: activeReadings(),
            now: EngineTime(wall: startDate, continuous: 62), event: .arm(oldPlan))
        #expect(lateArm.actions == [.inactive])
    }

    @Test func switchUserAndExternalFlagStopSession() throws {
        let (state, session) = try activeState(duration: 3600, floor: 20)
        let userChanged = Engine.step(
            state: state, readings: activeReadings(consoleUID: 502),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick)
        #expect(userChanged.state.lastStopReason == .logout)
        let flagChanged = Engine.step(
            state: state, readings: activeReadings(flag: .off),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick)
        #expect(flagChanged.state.lastStopReason == .externalFlagChange)
        let flagUnreadable = Engine.step(
            state: state, readings: activeReadings(flag: .unknown),
            now: EngineTime(wall: startDate, continuous: 1), event: .tick)
        #expect(flagUnreadable.state.lastStopReason == .flagStateUnknown)
        #expect(session.generation == 1)
    }

    @Test func automaticSleepRequiresClosedLidAndNoPositiveDeskModeSignal() {
        #expect(
            Engine.shouldRequestSleep(
                policy: .auto, readings: Readings(lid: .closed, deskMode: false)))
        #expect(
            !Engine.shouldRequestSleep(
                policy: .auto, readings: Readings(lid: .closed, deskMode: true)))
        #expect(
            Engine.shouldRequestSleep(
                policy: .auto, readings: Readings(lid: .closed, deskMode: nil)))
        #expect(
            !Engine.shouldRequestSleep(
                policy: .auto, readings: Readings(lid: .unknown, deskMode: false)))
        #expect(
            !Engine.shouldRequestSleep(
                policy: .auto, readings: Readings(lid: .open, deskMode: false)))
        #expect(Engine.shouldRequestSleep(policy: .now, readings: Readings(lid: .open)))
        #expect(
            !Engine.shouldRequestSleep(
                policy: .never, readings: Readings(lid: .closed, deskMode: false)))
    }

    @Test func reducerPreservesHardDeadlineAcrossDeterministicRandomExtensions() throws {
        let policy = Policy(maxDuration: 8 * 3600)
        let (initial, session) = try activeState(duration: 2 * 3600, floor: 20, policy: policy)
        var state = initial
        var seed: UInt64 = 0xC0FFEE
        for _ in 0..<200 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let extensionSeconds = TimeInterval((seed >> 32) % 7200 + 1)
            let transition = Engine.step(
                state: state,
                readings: activeReadings(),
                now: EngineTime(wall: startDate, continuous: 1),
                event: .extend(seconds: extensionSeconds, generation: session.generation),
                policy: policy
            )
            state = transition.state
            #expect((state.session?.deadlineContinuous ?? 0) <= session.maximumDeadlineContinuous)
        }
    }

    @Test func copyUsesHonestSleepAndOriginWording() {
        let start = Copy.startNotification(endsAt: startDate, floor: 20, origin: .ssh("athena"))
        #expect(start.title == "Roost is on")
        #expect(start.body.contains("Started from athena"))
        let stopped = Copy.stopNotification(reasonText: "Time is up.", sleepExpected: false)
        #expect(stopped.body == "Time is up. Normal sleep is back.")
        let sleeping = Copy.stopNotification(reasonText: "Time is up.", sleepExpected: true)
        #expect(sleeping.body == "Time is up. Normal sleep is back. Sleeping now.")
    }

    @Test func projectionRequiresThreeRecentDischargingSamplesAcrossTwoMinutes() {
        let nowWall = startDate
        let insufficient = [
            BatterySample(continuousTime: 0, percentage: 60),
            BatterySample(continuousTime: 60, percentage: 59),
        ]
        #expect(
            BatteryProjection.estimateFloor(
                samples: insufficient, floorPercent: 20, nowContinuous: 60, nowWall: nowWall) == nil
        )
        let samples = [
            BatterySample(continuousTime: 0, percentage: 60),
            BatterySample(continuousTime: 120, percentage: 58),
            BatterySample(continuousTime: 240, percentage: 56),
        ]
        let estimate = BatteryProjection.estimateFloor(
            samples: samples, floorPercent: 20, nowContinuous: 240, nowWall: nowWall)
        #expect(estimate?.secondsRemaining == 2160)
        #expect(estimate?.at == nowWall.addingTimeInterval(2160))
        let later = BatteryProjection.estimateFloor(
            samples: samples,
            floorPercent: 20,
            nowContinuous: 300,
            nowWall: nowWall,
            lookback: 3600
        )
        #expect(later?.secondsRemaining == 2100)
        #expect(
            BatteryProjection.estimateFloor(
                samples: samples,
                floorPercent: 20,
                nowContinuous: 1000,
                nowWall: nowWall,
                lookback: 3600
            ) == nil
        )
        #expect(
            BatteryProjection.estimateFloor(
                samples: samples.map {
                    BatterySample(
                        continuousTime: $0.continuousTime, percentage: $0.percentage, onAC: true)
                }, floorPercent: 20, nowContinuous: 240, nowWall: nowWall) == nil)
    }

    @Test func fakeClockSeparatesContinuousAndWallTimeAndFakesRecordActions() {
        let clock = FakeClock(wall: startDate, continuous: 10)
        clock.advance(60)
        clock.jumpWallClock(by: -3600)
        #expect(clock.now().continuous == 70)
        #expect(clock.now().wall == startDate.addingTimeInterval(-3540))
        let sensors = FakeSensors(Readings(batteryPercent: 55))
        sensors.readings = Readings(batteryPercent: 50)
        #expect(sensors.readings.batteryPercent == 50)
        let flag = FakeFlag()
        flag.set(.on)
        #expect(flag.writeHistory == [.on])
        let sleep = FakeSleep()
        sleep.request(.auto, at: clock.now())
        #expect(sleep.requests.count == 1)
        let store = FakeStore()
        let notifier = FakeNotifier()
        notifier.post(title: "Title", body: "Body", eventID: "event")
        #expect(notifier.notifications.first?.eventID == "event")
        #expect(store.sessions.isEmpty)
    }

    private func activeState(
        duration: TimeInterval,
        floor: Int,
        policy: Policy = Policy(warnBefore: 0)
    ) throws -> (Engine.State, Session) {
        let now = EngineTime(wall: startDate, continuous: 0)
        let plan = try Engine.preflight(
            request: PreflightRequest(
                duration: duration, floorPercent: floor, ownerUID: 501, origin: .ssh("athena"),
                now: now),
            readings: Readings(batteryPercent: 80, lid: .open, flag: .off, bootID: "boot-1"),
            policy: policy,
            existing: nil
        ).get()
        let armed = Engine.step(
            state: Engine.State(), readings: activeReadings(), now: now, event: .arm(plan),
            policy: policy)
        let activated = Engine.step(
            state: armed.state, readings: activeReadings(), now: now,
            event: .activated(generation: plan.session.generation), policy: policy)
        return (activated.state, plan.session)
    }

    private func activeReadings(
        battery: Int? = 80,
        ac: Bool = false,
        thermal: ThermalState = .nominal,
        temperature: Double? = nil,
        flag: FlagState = .on,
        consoleUID: UInt32? = 501
    ) -> Readings {
        Readings(
            batteryPercent: battery,
            onAC: ac,
            packTemperatureC: temperature,
            lid: .open,
            thermal: thermal,
            deskMode: false,
            flag: flag,
            consoleUID: consoleUID,
            bootID: "boot-1"
        )
    }
}
