import Foundation
import RoostAppModel
import RoostCore
import RoostIPC
import Testing

struct HookTests {
    private let env = GalleryFixtures.environment
    private let hooks = Config.Hooks(
        onStart: "say started", onWarn: "say warn", onStop: "curl -d \"$ROOST_MESSAGE\" ntfy.sh/x")

    private var snapshot: StateSnapshot {
        GalleryFixtures.panelStates.first { $0.0 == "on" }!.1.snapshot!
    }

    private var endingEvent: Event {
        Event(
            type: .ending, eventID: "end-1", needAck: true, reasonCode: "deadline",
            reason: "Time is up.", sleepExpected: true)
    }

    @Test func plannerSetsTheDocumentedEnvironment() throws {
        let plan = try #require(
            NotificationPlanner.plan(event: endingEvent, snapshot: snapshot, environment: env))
        let hook = try #require(
            HookPlanner.plan(
                event: endingEvent, notification: plan, snapshot: snapshot, hooks: hooks))
        #expect(hook.event == .stop)
        #expect(hook.command == hooks.onStop)
        #expect(hook.holdsAckFor == "STOP-gallery-session")
        #expect(hook.id == "stop-end-1")
        let session = try #require(snapshot.session)
        #expect(
            hook.environment == [
                "ROOST_EVENT": "stop",
                "ROOST_REASON": "deadline",
                "ROOST_TITLE": "Roost is off",
                "ROOST_MESSAGE": "Time is up. Normal sleep is back. Sleeping now.",
                "ROOST_SESSION_ID": "gallery-session",
                "ROOST_ENDS_AT": session.endsAt,
                "ROOST_REMAINING": String(Int(session.remainingSeconds)),
                "ROOST_ORIGIN": session.origin,
                "ROOST_BATTERY": snapshot.battery.percent.map(String.init) ?? "",
                "ROOST_SLEEP_EXPECTED": "1",
            ])

        let start = Event(type: .started, eventID: "start-1", needAck: true)
        let startPlan = try #require(
            NotificationPlanner.plan(event: start, snapshot: snapshot, environment: env))
        let startHook = try #require(
            HookPlanner.plan(
                event: start, notification: startPlan, snapshot: snapshot, hooks: hooks))
        #expect(startHook.event == .start)
        #expect(startHook.environment["ROOST_REASON"] == "started")
        #expect(startHook.holdsAckFor == nil)

        let warn = Event(
            type: .warning, eventID: "warn-1", needAck: true, warning: "battery_floor",
            batteryPercent: 25, thresholdPercent: 25)
        let warnPlan = try #require(
            NotificationPlanner.plan(event: warn, snapshot: snapshot, environment: env))
        let warnHook = try #require(
            HookPlanner.plan(event: warn, notification: warnPlan, snapshot: snapshot, hooks: hooks))
        #expect(warnHook.event == .warn)
        #expect(warnHook.environment["ROOST_REASON"] == "battery_floor")
    }

    @Test func urgentEndsAndEmptyCommandsRunNoHook() throws {
        for code in ["thermal_critical", "shutdown", "failsafe_recovery"] {
            let event = Event(type: .ending, eventID: "e", needAck: true, reasonCode: code)
            let plan = try #require(
                NotificationPlanner.plan(event: event, snapshot: snapshot, environment: env))
            #expect(
                HookPlanner.plan(event: event, notification: plan, snapshot: snapshot, hooks: hooks)
                    == nil, "\(code) must skip hooks")
        }
        let plan = try #require(
            NotificationPlanner.plan(event: endingEvent, snapshot: snapshot, environment: env))
        #expect(
            HookPlanner.plan(
                event: endingEvent, notification: plan, snapshot: snapshot,
                hooks: Config.Hooks(onStop: "   ")) == nil)
    }

    @Test func stopAckWaitsForTheStopHookAndTheBanner() throws {
        var state = AppState(
            snapshot: snapshot, config: Config(hooks: hooks), now: env.now,
            authorization: .authorized)
        let received = AppReducer.reduce(
            state: state, input: .response(Response(id: "r", state: snapshot, event: endingEvent)),
            env: env)
        state = received.0
        guard case .runHook(let hook)? = received.1.first, case .post(let plan)? = received.1.last
        else {
            Issue.record("ending should run the hook and post the banner: \(received.1)")
            return
        }
        #expect(received.1.count == 2)
        #expect(state.runningStopHooks == ["STOP-gallery-session"])

        let posted = AppReducer.reduce(
            state: state, input: .notificationPosted(identifier: plan.identifier, success: true),
            env: env)
        state = posted.0
        #expect(!posted.1.contains(.ack(eventID: "end-1")), "ack must wait for on_stop")
        #expect(state.acksAwaitingHooks["STOP-gallery-session"] == ["end-1"])

        let duplicate = AppReducer.reduce(
            state: state,
            input: .response(Response(id: "r2", state: snapshot, event: endingEvent)), env: env)
        state = duplicate.0
        #expect(duplicate.1.isEmpty, "the same event must not rerun the hook or ack early")

        let finished = AppReducer.reduce(
            state: state, input: .hookFinished(id: hook.id, holdsAckFor: hook.holdsAckFor),
            env: env)
        #expect(finished.1 == [.ack(eventID: "end-1")])
        #expect(finished.0.runningStopHooks.isEmpty)
        #expect(finished.0.acksAwaitingHooks.isEmpty)
    }

    @Test func hookFinishingFirstLetsTheBannerAckImmediately() throws {
        var state = AppState(
            snapshot: snapshot, config: Config(hooks: hooks), now: env.now,
            authorization: .authorized)
        let received = AppReducer.reduce(
            state: state, input: .response(Response(id: "r", state: snapshot, event: endingEvent)),
            env: env)
        state = received.0
        guard case .runHook(let hook)? = received.1.first, case .post(let plan)? = received.1.last
        else {
            Issue.record("expected hook and post")
            return
        }
        let finished = AppReducer.reduce(
            state: state, input: .hookFinished(id: hook.id, holdsAckFor: hook.holdsAckFor),
            env: env)
        state = finished.0
        #expect(finished.1.isEmpty)
        let posted = AppReducer.reduce(
            state: state, input: .notificationPosted(identifier: plan.identifier, success: true),
            env: env)
        #expect(posted.1 == [.ack(eventID: "end-1")])
    }

    @Test func startHookNeverDelaysTheStartAck() throws {
        var state = AppState(
            snapshot: snapshot, config: Config(hooks: hooks), now: env.now,
            authorization: .authorized)
        let received = AppReducer.reduce(
            state: state,
            input: .response(
                Response(
                    id: "r", state: snapshot,
                    event: Event(type: .started, eventID: "start-1", needAck: true))),
            env: env)
        state = received.0
        guard case .runHook(let hook)? = received.1.first, case .post(let plan)? = received.1.last
        else {
            Issue.record("expected hook and post")
            return
        }
        #expect(hook.event == .start)
        let posted = AppReducer.reduce(
            state: state, input: .notificationPosted(identifier: plan.identifier, success: true),
            env: env)
        #expect(posted.1 == [.ack(eventID: "start-1")])
    }

    @Test func runnerPassesTheEnvironmentAndEnforcesTheTimeout() throws {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("roost-hook-\(UUID().uuidString).txt").path
        let hook = HookRun(
            id: "h", event: .stop,
            command: "printf '%s|%s' \"$ROOST_EVENT\" \"$ROOST_MESSAGE\" > '\(output)'",
            environment: ["ROOST_EVENT": "stop", "ROOST_MESSAGE": "Time is up."])
        let result = HookRunner.run(
            hook, shell: "/bin/sh", baseEnvironment: ["PATH": "/usr/bin:/bin"])
        #expect(result.exitCode == 0)
        #expect(!result.timedOut)
        #expect(try String(contentsOfFile: output, encoding: .utf8) == "stop|Time is up.")

        let failing = HookRunner.run(
            HookRun(id: "f", event: .warn, command: "exit 3", environment: [:]),
            shell: "/bin/sh", baseEnvironment: [:])
        #expect(failing.exitCode == 3)

        let slow = HookRunner.run(
            HookRun(id: "s", event: .start, command: "exec sleep 10", environment: [:]),
            shell: "/bin/sh", timeout: 0.3, baseEnvironment: ["PATH": "/usr/bin:/bin"])
        #expect(slow.timedOut)
        #expect(slow.exitCode == nil)
        #expect(slow.duration < 3)

        let missing = HookRunner.run(
            HookRun(id: "m", event: .start, command: "true", environment: [:]),
            shell: "/nonexistent/zsh")
        #expect(missing.launchError != nil)
    }
}
