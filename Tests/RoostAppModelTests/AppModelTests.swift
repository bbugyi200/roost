import Foundation
import RoostAppModel
import RoostCore
import RoostIPC
import RoostTestSupport
import Testing

struct AppModelTests {
    private let env = GalleryFixtures.environment

    @Test func launchUsesConfigAndStartsPortableEffects() {
        let config = Config(defaultDuration: "45m", defaultFloor: 30)
        let (state, effects) = AppReducer.reduce(
            state: AppState(),
            input: .launch(config: config, policy: Policy(), firstRunDone: false),
            env: env)
        #expect(state.selectedDuration == .custom)
        #expect(state.customDurationText == "45m")
        #expect(state.selectedFloor == 30)
        #expect(!state.firstRunDone)
        #expect(
            effects == [
                .fetchLog(limit: 5), .send(Request(id: "app-0", operation: .subscribe)),
            ])

        let (preset, _) = AppReducer.reduce(
            state: state,
            input: .launch(
                config: Config(defaultDuration: "1h", defaultFloor: 10), policy: Policy(),
                firstRunDone: true), env: env)
        #expect(preset.selectedDuration == .oneHour)
        #expect(preset.selectedFloor == 10)

        let constrained = AppReducer.reduce(
            state: state,
            input: .launch(
                config: Config(defaultDuration: "4h"), policy: Policy(maxDuration: 3600),
                firstRunDone: true), env: env
        ).0
        let constrainedPanel = AppPresenter.panel(constrained)
        #expect(constrained.selectedDuration == .fourHours)
        #expect(!constrainedPanel.primaryEnabled)
        #expect(
            constrainedPanel.durationChips.first { $0.title == Copy.App.durationFourHours }?
                .disabled
                == true)
    }

    @Test func successfulStartDismissesAndPersistsFirstRunCard() {
        let snapshot = GalleryFixtures.panelStates.first { $0.0 == "on" }!.1.snapshot!
        let (state, effects) = AppReducer.reduce(
            state: AppState(snapshot: snapshot, firstRunDone: false),
            input: .requestResult(Response(id: "start", state: snapshot)), env: env)
        #expect(state.firstRunDone)
        #expect(effects == [.persistFirstRunDone])
    }

    @Test func allowedNotificationAuthorizationDismissesFirstRunCardOnce() {
        for authorization in [NotificationAuthorization.authorized, .provisional] {
            let result = AppReducer.reduce(
                state: AppState(firstRunDone: false),
                input: .authorizationChanged(authorization), env: env)
            #expect(result.0.firstRunDone)
            #expect(result.1 == [.persistFirstRunDone])

            let alreadyDone = AppReducer.reduce(
                state: result.0, input: .authorizationChanged(authorization), env: env)
            #expect(alreadyDone.0.firstRunDone)
            #expect(alreadyDone.1.isEmpty)
        }
    }

    @Test func undecidedOrDeniedAuthorizationKeepsFirstRunCard() {
        for authorization in [NotificationAuthorization.unknown, .notDetermined, .denied] {
            let result = AppReducer.reduce(
                state: AppState(firstRunDone: false),
                input: .authorizationChanged(authorization), env: env)
            #expect(!result.0.firstRunDone)
            #expect(result.1.isEmpty)
        }
    }

    @Test func firstRunAuthorizationButtonMatchesSystemPromptAvailability() {
        for authorization in [NotificationAuthorization.unknown, .notDetermined] {
            let state = AppState(firstRunDone: false, authorization: authorization)
            #expect(
                AppPresenter.panel(state).allowNotificationsButton == Copy.App.allowNotifications)
        }
        let denied = AppPresenter.panel(
            AppState(firstRunDone: false, authorization: .denied))
        #expect(denied.allowNotificationsButton == nil)
    }

    @Test func configurationErrorIsOneFooterLineAndKeepsDefaults() {
        var state = AppState(configError: "invalid value")
        state.config = Config()
        let presentation = AppPresenter.panel(state)
        #expect(presentation.footer.filter { $0.contains("Config could not be read") }.count == 1)
        #expect(presentation.footer.last == Copy.App.configError("invalid value"))
        #expect(state.config.defaultDuration == "2h")
        #expect(state.config.defaultFloor == 20)
    }

    @Test func reducerHandlesUserActionsAndRequestOrigins() {
        var state = AppState(
            connection: .connected, snapshot: StateSnapshot(battery: BatterySnapshot(percent: 80)),
            now: env.now)
        state.selectedFloor = 20
        var result = AppReducer.reduce(
            state: state, input: .userAction(.selectDuration(.oneHour)), env: env)
        state = result.0
        #expect(state.selectedDuration == .oneHour)
        result = AppReducer.reduce(
            state: state, input: .userAction(.selectFloor(30)), env: env)
        state = result.0
        #expect(state.selectedFloor == 30)
        result = AppReducer.reduce(state: state, input: .userAction(.start), env: env)
        guard case .send(let start)? = result.1.first else {
            Issue.record("start should emit an IPC request")
            return
        }
        #expect(start.operation == .on)
        #expect(start.durationSeconds == 3600)
        #expect(start.floorPercent == 30)
        #expect(start.origin == "menu")

        let extend = AppReducer.reduce(
            state: state, input: .userAction(.extend(1800)), env: env
        ).1
        #expect(
            extend == [
                .send(
                    Request(id: "app-0", operation: .extend, origin: "menu", extensionSeconds: 1800)
                )
            ])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.stop), env: env
            ).1 == [
                .send(Request(id: "app-0", operation: .off, origin: "menu", sleep: .auto))
            ])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.stopAndSleep), env: env
            ).1 == [
                .send(Request(id: "app-0", operation: .off, origin: "menu", sleep: .now))
            ])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.keyboard(.commandPeriod)), env: env
            ).1 == [
                .send(Request(id: "app-0", operation: .off, origin: "menu", sleep: .auto))
            ])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.keyboard(.return)), env: env
            ).1.first != nil)

        let (dismissed, persist) = AppReducer.reduce(
            state: state, input: .userAction(.dismissFirstRun), env: env)
        #expect(dismissed.firstRunDone)
        #expect(persist == [.persistFirstRunDone])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.openPanel), env: env
            ).1 == [.openPanel])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.closePanel), env: env
            ).1 == [.closePanel])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.requestAuthorization), env: env
            ).1 == [.requestAuthorization])
        #expect(
            AppReducer.reduce(
                state: state, input: .userAction(.fetchRecentSessions), env: env
            ).1 == [.fetchLog(limit: 5)])

        var blocked = state
        blocked.snapshot?.battery.percent = 18
        #expect(
            AppReducer.reduce(
                state: blocked, input: .userAction(.start), env: env
            ).1.isEmpty)
    }

    @Test func notificationActionsUseNotificationOrigin() {
        let state = AppState()
        #expect(
            AppReducer.reduce(
                state: state, input: .notificationAction(.extendThirty), env: env
            ).1 == [
                .send(
                    Request(
                        id: "app-0", operation: .extend, origin: "notification",
                        extensionSeconds: 1800))
            ])
        #expect(
            AppReducer.reduce(
                state: state, input: .notificationAction(.extendSixty), env: env
            ).1 == [
                .send(
                    Request(
                        id: "app-0", operation: .extend, origin: "notification",
                        extensionSeconds: 3600))
            ])
        #expect(
            AppReducer.reduce(
                state: state, input: .notificationAction(.stop), env: env
            ).1 == [
                .send(Request(id: "app-0", operation: .off, origin: "notification", sleep: .auto))
            ])
        #expect(
            AppReducer.reduce(
                state: state, input: .notificationAction(.open), env: env
            ).1 == [.openPanel])
    }

    @Test func connectionBackoffAndProblemThresholdUseInjectedTime() {
        var state = AppState()
        let delays: [Double] = [0.5, 1, 2, 4, 5, 5]
        for delay in delays {
            let result = AppReducer.reduce(
                state: state, input: .disconnected(.unreachable), env: env)
            state = result.0
            #expect(result.1 == [.scheduleReconnect(after: delay)])
            #expect(!state.isProblem)
        }
        let tick = AppReducer.reduce(
            state: state, input: .tick,
            env: AppEnvironment(
                now: env.now.addingTimeInterval(10), localeIdentifier: env.localeIdentifier,
                timeZoneIdentifier: env.timeZoneIdentifier))
        #expect(tick.0.isProblem)
        #expect(
            AppReducer.reduce(
                state: state, input: .reconnect, env: env
            ).1 == [
                .send(Request(id: "app-0", operation: .subscribe))
            ])
        let installed = AppReducer.reduce(
            state: state, input: .disconnected(.notInstalled), env: env)
        #expect(installed.0.connection == .notInstalled)
        #expect(!installed.0.isProblem)
        #expect(installed.1 == [.scheduleReconnect(after: 5)])
        #expect(
            AppReducer.reduce(
                state: installed.0, input: .reconnect, env: env
            ).1 == [.send(Request(id: "app-0", operation: .subscribe))])

        let connected = AppReducer.reduce(state: state, input: .connected, env: env)
        #expect(connected.0.connection == .connected)
        #expect(connected.0.reconnectAttempt == 0)
        #expect(connected.0.unreachableSince == nil)
    }

    @Test func customDurationPreviewAndValidation() {
        var state = AppState(
            now: env.now, localeIdentifier: env.localeIdentifier,
            timeZoneIdentifier: env.timeZoneIdentifier)
        let custom = AppReducer.reduce(
            state: state, input: .userAction(.customDurationChanged("45m")), env: env)
        state = custom.0
        let presentation = AppPresenter.panel(state)
        #expect(presentation.kind == .customEntry)
        #expect(presentation.customPreview == "Ends 3:35 PM")
        #expect(presentation.customError == nil)
        #expect(presentation.primaryEnabled)

        state =
            AppReducer.reduce(
                state: state, input: .userAction(.customDurationChanged("30s")), env: env
            ).0
        #expect(AppPresenter.panel(state).customError == Copy.App.customDurationTooShort)
        #expect(!AppPresenter.panel(state).primaryEnabled)
        state =
            AppReducer.reduce(
                state: state, input: .userAction(.customDurationChanged("9h")), env: env
            ).0
        #expect(AppPresenter.panel(state).customError == Copy.App.customDurationTooLong)
        #expect(!AppPresenter.panel(state).primaryEnabled)
        state =
            AppReducer.reduce(
                state: state, input: .userAction(.customDurationChanged("nonsense")), env: env
            ).0
        #expect(AppPresenter.panel(state).customError == Copy.App.customDurationInvalid)
    }

    @Test func notificationsPlanAllAckableEventKindsAndSuppressDuplicates() {
        let snapshot = GalleryFixtures.panelStates.first { $0.0 == "on" }!.1.snapshot!
        let start = NotificationPlanner.plan(
            event: Event(type: .started, eventID: "e1", needAck: true), snapshot: snapshot,
            environment: GalleryFixtures.environment)
        #expect(start?.identifier == "START-gallery-session")
        #expect(start?.category == .start)
        #expect(start?.actions.map(\.identifier) == ["EXTEND_30", "STOP"])
        #expect(start?.userInfo == ["session_id": "gallery-session", "event_id": "e1"])
        #expect(start?.threadIdentifier == "roost")
        #expect(start?.usesDefaultSound == true)
        let warning = NotificationPlanner.plan(
            event: Event(type: .warning, eventID: "e2", needAck: true, warning: "deadline"),
            snapshot: snapshot, environment: GalleryFixtures.environment)
        #expect(warning?.identifier == "WARN-gallery-session-deadline")
        #expect(warning?.title == "Roost ends in 1 hour 42 minutes")
        #expect(warning?.actions.map(\.identifier) == ["EXTEND_30", "EXTEND_60", "STOP"])
        let floor = NotificationPlanner.plan(
            event: Event(
                type: .warning, eventID: "e3", needAck: true, warning: "battery_floor",
                batteryPercent: 25, thresholdPercent: 20), snapshot: snapshot,
            environment: GalleryFixtures.environment)
        #expect(floor?.identifier == "WARN-gallery-session-battery_floor")
        #expect(floor?.title == "Roost ends soon")
        #expect(floor?.body == "Battery is at 25% · Roost stops at 20%.")
        let ending = NotificationPlanner.plan(
            event: Event(
                type: .ending, eventID: "e4", needAck: true, reasonCode: "deadline",
                reason: "Time is up.", sleepExpected: true), snapshot: snapshot,
            environment: GalleryFixtures.environment)
        #expect(ending?.identifier == "STOP-gallery-session")
        #expect(ending?.body == "Time is up. Normal sleep is back. Sleeping now.")
        #expect(ending?.actions.isEmpty == true)
        #expect(
            NotificationPlanner.plan(
                event: Event(type: .ended), snapshot: snapshot,
                environment: GalleryFixtures.environment) == nil)

        var state = AppState(snapshot: snapshot, now: env.now, authorization: .authorized)
        let first = AppReducer.reduce(
            state: state,
            input: .response(
                Response(
                    id: "s", state: snapshot,
                    event: Event(type: .started, eventID: "e1", needAck: true))),
            env: env)
        state = first.0
        #expect(first.1.count == 1)
        guard case .post(let plan) = first.1[0] else {
            Issue.record("started event should post")
            return
        }
        let pendingDuplicate = AppReducer.reduce(
            state: state,
            input: .response(
                Response(
                    id: "s-duplicate", state: snapshot,
                    event: Event(type: .started, eventID: "e1-duplicate", needAck: true))), env: env
        )
        #expect(pendingDuplicate.1.isEmpty)
        state = pendingDuplicate.0
        let posted = AppReducer.reduce(
            state: state, input: .notificationPosted(identifier: plan.identifier, success: true),
            env: env)
        state = posted.0
        #expect(posted.1 == [.ack(eventID: "e1"), .ack(eventID: "e1-duplicate")])
        let duplicate = AppReducer.reduce(
            state: state,
            input: .response(
                Response(
                    id: "s2", state: snapshot,
                    event: Event(type: .started, eventID: "e1-again", needAck: true))), env: env)
        #expect(duplicate.1 == [.ack(eventID: "e1-again")])
    }

    @Test func ackRequiresSuccessfulPostAndAllowedAuthorization() {
        let snapshot = GalleryFixtures.panelStates.first { $0.0 == "on" }!.1.snapshot!
        for (authorization, succeeded) in [
            (NotificationAuthorization.denied, true),
            (.authorized, false),
            (.notDetermined, true),
        ] {
            var state = AppState(snapshot: snapshot, authorization: authorization)
            let planned = AppReducer.reduce(
                state: state,
                input: .response(
                    Response(
                        id: "r", state: snapshot,
                        event: Event(
                            type: .warning, eventID: "warn", needAck: true, warning: "deadline"))),
                env: env)
            state = planned.0
            guard case .post(let plan)? = planned.1.first else {
                Issue.record("ackable event should produce a post plan")
                continue
            }
            let result = AppReducer.reduce(
                state: state,
                input: .notificationPosted(identifier: plan.identifier, success: succeeded),
                env: env)
            #expect(!result.1.contains(.ack(eventID: "warn")))
        }

        var deniedState = AppState(snapshot: snapshot, authorization: .denied)
        let deniedPlan = AppReducer.reduce(
            state: deniedState,
            input: .response(
                Response(
                    id: "denied", state: snapshot,
                    event: Event(type: .started, eventID: "denied-event", needAck: true))), env: env
        )
        deniedState = deniedPlan.0
        guard case .post(let plan)? = deniedPlan.1.first else {
            Issue.record("started event should produce a plan")
            return
        }
        deniedState =
            AppReducer.reduce(
                state: deniedState,
                input: .notificationPosted(identifier: plan.identifier, success: true), env: env
            ).0
        deniedState =
            AppReducer.reduce(
                state: deniedState, input: .authorizationChanged(.authorized), env: env
            ).0
        let duplicate = AppReducer.reduce(
            state: deniedState,
            input: .response(
                Response(
                    id: "denied-again", state: snapshot,
                    event: Event(type: .started, eventID: "denied-event-again", needAck: true))),
            env: env)
        #expect(duplicate.1.isEmpty)
    }

    @Test func lidSoundIsRateLimitedAndOnlyRunsForEnabledActiveSessions() {
        var state = AppState(
            snapshot: GalleryFixtures.panelStates.first { $0.0 == "on" }!.1.snapshot,
            config: Config(lidCloseSound: true), now: env.now)
        let lid = Response(id: "l", state: state.snapshot!, event: Event(type: .lid))
        let first = AppReducer.reduce(state: state, input: .response(lid), env: env)
        state = first.0
        #expect(first.1 == [.playLidSound])
        #expect(AppReducer.reduce(state: state, input: .response(lid), env: env).1.isEmpty)
        state.config.lidCloseSound = false
        let later = AppReducer.reduce(
            state: state, input: .response(lid),
            env: AppEnvironment(
                now: env.now.addingTimeInterval(11), localeIdentifier: env.localeIdentifier,
                timeZoneIdentifier: env.timeZoneIdentifier))
        #expect(later.1.isEmpty)
    }

    @Test func reducerConsumesRequestRefusalsAndLogResults() {
        let refusal = IPCError(code: .belowFloor, message: "Low battery.", hint: "Plug in.")
        let refused = AppReducer.reduce(
            state: AppState(), input: .requestRefused(refusal), env: env)
        #expect(refused.0.snapshot?.problem?.code == "below_floor")
        let entries = [
            SessionLogEntry(startedAt: "a", endedAt: "b", reason: "one"),
            SessionLogEntry(startedAt: "c", endedAt: "d", reason: "two"),
        ]
        let logs = AppReducer.reduce(
            state: refused.0, input: .logEntries(entries), env: env)
        #expect(logs.0.recentSessions == entries)
        let reload = AppReducer.reduce(
            state: logs.0,
            input: .reloadConfig(
                config: Config(defaultFloor: 10), policy: Policy(minFloor: 15), error: "bad"),
            env: env)
        #expect(reload.0.config.defaultFloor == 10)
        #expect(reload.0.policy.minFloor == 15)
        #expect(reload.0.configError == "bad")
        let response = AppReducer.reduce(
            state: reload.0, input: .requestResult(Response(id: "r", state: StateSnapshot())),
            env: env)
        #expect(response.0.snapshot == StateSnapshot())
    }

    @Test func presentersMatchPortableGolden() throws {
        let actual = GalleryFixtures.textDump()
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Goldens")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("presenters.txt")
        if ProcessInfo.processInfo.environment["ROOST_UPDATE_GOLDENS"] == "1" {
            try actual.write(to: url, atomically: true, encoding: .utf8)
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("missing presenters golden; rerun with ROOST_UPDATE_GOLDENS=1")
            return
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == actual)
    }
}

struct NotificationContractTests {
    @Test func registeredCategoriesMatchTheContractAndThePlans() {
        let categories = NotificationPlanner.categories
        #expect(categories.map(\.identifier) == ["START", "WARN", "STOP"])
        #expect(
            categories[0].actions == [
                NotificationAction(identifier: "EXTEND_30", title: "+30 min"),
                NotificationAction(identifier: "STOP", title: "Stop", destructive: true),
            ])
        #expect(
            categories[1].actions == [
                NotificationAction(identifier: "EXTEND_30", title: "+30 min"),
                NotificationAction(identifier: "EXTEND_60", title: "+1 hour"),
                NotificationAction(identifier: "STOP", title: "Stop"),
            ])
        #expect(categories[2].actions.isEmpty)

        let snapshot = GalleryFixtures.panelStates.first { $0.0 == "on" }!.1.snapshot!
        let events = [
            Event(type: .started, eventID: "s", needAck: true),
            Event(type: .warning, eventID: "w", needAck: true, warning: "deadline"),
            Event(type: .ending, eventID: "e", needAck: true, reason: "Time is up."),
        ]
        for (event, category) in zip(events, categories) {
            let plan = NotificationPlanner.plan(
                event: event, snapshot: snapshot, environment: GalleryFixtures.environment)
            #expect(plan?.category == category.category)
            #expect(plan?.actions == category.actions)
        }
    }

    @Test func responseIdentifiersMapToReducerActionsWithNotificationOrigin() {
        let defaultID = "com.apple.UNNotificationDefaultActionIdentifier"
        let cases: [(String, AppNotificationAction?)] = [
            ("EXTEND_30", .extendThirty), ("EXTEND_60", .extendSixty), ("STOP", .stop),
            (defaultID, .open), ("com.apple.UNNotificationDismissActionIdentifier", nil),
            ("UNKNOWN", nil),
        ]
        for (identifier, expected) in cases {
            #expect(
                AppNotificationAction(
                    actionIdentifier: identifier, defaultActionIdentifier: defaultID) == expected)
        }

        let env = GalleryFixtures.environment
        let requests = [AppNotificationAction.extendThirty, .extendSixty, .stop].flatMap {
            action in
            AppReducer.reduce(state: AppState(), input: .notificationAction(action), env: env).1
        }
        #expect(
            requests == [
                .send(
                    Request(
                        id: "app-0", operation: .extend, origin: "notification",
                        extensionSeconds: 1800)),
                .send(
                    Request(
                        id: "app-0", operation: .extend, origin: "notification",
                        extensionSeconds: 3600)),
                .send(Request(id: "app-0", operation: .off, origin: "notification", sleep: .auto)),
            ])
    }

    @Test func notificationStatusReportRendersJSONAndText() throws {
        let report = NotificationStatusReport(
            bundleID: "com.bbugyi.roost", authorization: .notDetermined, alertStyle: .banner,
            soundEnabled: true)
        #expect(
            try report.jsonText() == """
                {
                  "alert_style" : "banner",
                  "authorization" : "not_determined",
                  "bundle_id" : "com.bbugyi.roost",
                  "schema_version" : 1,
                  "sound_enabled" : true
                }

                """)
        #expect(
            report.humanText() == """
                Roost notifications
                  bundle         com.bbugyi.roost
                  authorization  not determined
                  alert style    banner
                  sound          on

                """)
        let decoded = try JSONDecoder().decode(
            NotificationStatusReport.self, from: Data(try report.jsonText().utf8))
        #expect(decoded == report)
        for value in ["unknown", "not_determined", "denied", "authorized", "provisional"] {
            #expect(NotificationAuthorization(rawValue: value)?.rawValue == value)
        }
    }
}

struct FakeDaemonSessionCycleTests {
    @Test func sessionCycleStreamsEventSequenceAndRecordsAcks() {
        #expect(FakeDaemonScenario.parse("session-cycle") == .sessionCycle)
        let daemon = FakeDaemon(scenario: .sessionCycle, now: Date(timeIntervalSince1970: 1000))
        let request = Request(operation: .subscribe)
        let events = daemon.handle(request).compactMap(\.event)
        #expect(events.map(\.type) == [.state, .started, .warning, .lid, .ending, .ended])
        #expect(events[1].needAck)
        #expect(events[2].warning == "deadline")
        #expect(events[4].reasonCode == "deadline")
        #expect(events[4].sleepExpected == true)
        #expect(events[5].sleep == "requested")

        _ = daemon.handle(Request(operation: .ack, eventID: "warning-0"))
        #expect(daemon.acknowledgedEventIDs == ["warning-0"])
        let started = daemon.handle(Request(operation: .on, durationSeconds: 3600))[0]
        #expect(started.state.active)
        _ = daemon.handle(Request(operation: .extend, extensionSeconds: 600))
        #expect(
            daemon.handle(Request(operation: .status))[0].state.session?.remainingSeconds == 4200)
        _ = daemon.handle(Request(operation: .off))
        #expect(!daemon.handle(Request(operation: .status))[0].state.active)
    }

    @Test func socketAcknowledgementsReachTheObserver() throws {
        let path = "/tmp/roost-\(UUID().uuidString.prefix(8)).sock"
        let daemon = FakeDaemon(scenario: .sessionCycle)
        let observed = AckRecorder()
        daemon.observeAcknowledgements { observed.append($0) }
        try daemon.startSocket(at: path)
        defer { daemon.stopSocket() }
        _ = try UnixSocketClient().exchange(
            Request(operation: .ack, eventID: "started-0"), at: path)
        _ = try UnixSocketClient().exchange(Request(operation: .status), at: path)
        #expect(observed.values == ["started-0"])
        #expect(daemon.acknowledgedEventIDs == ["started-0"])
    }
}

private final class AckRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    func append(_ value: String) {
        lock.lock()
        recorded.append(value)
        lock.unlock()
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}
