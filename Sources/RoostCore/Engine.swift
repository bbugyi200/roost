import Foundation

public enum Engine {
    public struct State: Equatable, Sendable {
        public var generation: UInt64
        public var session: Session?
        public var consecutiveFloorReadings: Int
        public var consecutiveHotPackReadings: Int
        public var seriousThermalStarted: TimeInterval?
        public var lastStopReason: StopReason?
        public var sleepPolicy: SleepPolicy?

        public init(
            generation: UInt64 = 0,
            session: Session? = nil,
            consecutiveFloorReadings: Int = 0,
            consecutiveHotPackReadings: Int = 0,
            seriousThermalStarted: TimeInterval? = nil,
            lastStopReason: StopReason? = nil,
            sleepPolicy: SleepPolicy? = nil
        ) {
            self.generation = generation
            self.session = session
            self.consecutiveFloorReadings = consecutiveFloorReadings
            self.consecutiveHotPackReadings = consecutiveHotPackReadings
            self.seriousThermalStarted = seriousThermalStarted
            self.lastStopReason = lastStopReason
            self.sleepPolicy = sleepPolicy
        }
    }

    public enum WarningKind: Equatable, Sendable {
        case deadline
        case batteryFloor(current: Int, threshold: Int)
    }

    public enum Event: Equatable, Sendable {
        case arm(SessionPlan)
        case activated(generation: UInt64)
        case tick
        case extend(seconds: TimeInterval, generation: UInt64)
        case stop(origin: SessionOrigin, policy: SleepPolicy, generation: UInt64)
        case interrupt(reason: StopReason, policy: SleepPolicy, generation: UInt64)
        case endCompleted(generation: UInt64)
    }

    public enum Output: Equatable, Sendable {
        case started(Session)
        case warning(WarningKind)
        case ending(StopReason)
        case ended(StopReason)
        case stateChanged(SessionStatus)
    }

    public enum Action: Equatable, Sendable {
        case arm(Session)
        case warn(WarningKind)
        case beginEnd(StopReason, SleepPolicy)
        case emit(Output)
        case refuse(Refusal)
        case inactive
    }

    public struct Transition: Equatable, Sendable {
        public var state: State
        public var actions: [Action]

        public init(state: State, actions: [Action]) {
            self.state = state
            self.actions = actions
        }
    }

    public static func preflight(
        request: PreflightRequest,
        readings: Readings,
        policy inputPolicy: Policy,
        existing: Session?
    ) -> Result<SessionPlan, Refusal> {
        let policy = inputPolicy.clamped()
        if let existing, [.arming, .active, .ending].contains(existing.status) {
            return .failure(.alreadyActive)
        }
        if existing == nil || existing?.status == .ended {
            if readings.flag == .on { return .failure(.foreignFlag) }
            if readings.flag == .unknown { return .failure(.flagStateUnknown) }
        }
        guard request.duration.isFinite, request.duration >= 60 else {
            return .failure(.durationTooShort)
        }
        guard request.duration <= policy.maxDuration else {
            return .failure(
                .policyMaximum(
                    requested: Int(request.duration.rounded(.up)),
                    maximum: Int(policy.maxDuration.rounded(.down))
                ))
        }
        guard (policy.minFloor...95).contains(request.floorPercent) else {
            return .failure(
                .floorOutOfRange(
                    requested: request.floorPercent,
                    minimum: policy.minFloor,
                    maximum: 95
                ))
        }
        if !readings.onAC {
            guard let battery = readings.batteryPercent else { return .failure(.batteryUnreadable) }
            if battery <= request.floorPercent {
                return .failure(.belowFloor(current: battery, floor: request.floorPercent))
            }
        }
        if readings.thermal == .serious || readings.thermal == .critical {
            return .failure(
                .tooHot(
                    thermal: readings.thermal,
                    packTemperatureC: readings.packTemperatureC,
                    maximumC: policy.maxBatteryTemperatureC
                ))
        }
        if let temperature = readings.packTemperatureC, temperature >= policy.maxBatteryTemperatureC
        {
            return .failure(
                .tooHot(
                    thermal: readings.thermal,
                    packTemperatureC: temperature,
                    maximumC: policy.maxBatteryTemperatureC
                ))
        }

        let generation = (existing?.generation ?? 0) &+ 1
        let deadline = request.now.continuous + request.duration
        let session = Session(
            id: request.sessionID,
            generation: generation,
            ownerUID: request.ownerUID,
            origin: request.origin,
            startedAt: request.now.wall,
            startedContinuous: request.now.continuous,
            deadlineContinuous: deadline,
            maximumDeadlineContinuous: request.now.continuous + policy.maxDuration,
            endsAt: request.now.wall.addingTimeInterval(request.duration),
            floorPercent: request.floorPercent,
            bootID: readings.bootID
        )
        return .success(SessionPlan(session: session))
    }

    /// A pure reducer. Sensor readings and the continuous clock are inputs, never queried here.
    public static func step(
        state inputState: State,
        readings: Readings,
        now: EngineTime,
        event: Event,
        policy inputPolicy: Policy = Policy()
    ) -> Transition {
        var state = inputState
        let policy = inputPolicy.clamped()
        var actions: [Action] = []

        switch event {
        case .arm(let plan):
            guard state.session.map({ [.arming, .active, .ending].contains($0.status) }) != true
            else {
                return Transition(state: state, actions: [.refuse(.alreadyActive)])
            }
            guard plan.session.generation == state.generation &+ 1 else {
                return Transition(state: state, actions: [.inactive])
            }
            state.generation = plan.session.generation
            state.session = plan.session
            state.consecutiveFloorReadings = 0
            state.consecutiveHotPackReadings = 0
            state.seriousThermalStarted = nil
            state.lastStopReason = nil
            state.sleepPolicy = nil
            actions = [.arm(plan.session)]

        case .activated(let generation):
            guard var session = currentSession(&state, generation: generation),
                session.status == .arming
            else {
                return Transition(state: state, actions: [.inactive])
            }
            session.status = .active
            state.session = session
            actions = [.emit(.started(session)), .emit(.stateChanged(.active))]

        case .tick:
            guard let session = state.session, session.status == .active else {
                return Transition(state: state, actions: [])
            }
            if session.bootID != nil, readings.bootID != nil, session.bootID != readings.bootID {
                actions = end(&state, reason: .rebooted, sleep: .auto)
                break
            }
            if let consoleUID = readings.consoleUID, consoleUID != session.ownerUID {
                actions = end(&state, reason: .logout, sleep: .auto)
                break
            }
            if readings.flag == .off {
                actions = end(&state, reason: .externalFlagChange, sleep: .auto)
                break
            }
            if readings.flag == .unknown {
                actions = end(&state, reason: .flagStateUnknown, sleep: .auto)
                break
            }
            if readings.thermal == .critical {
                actions = end(&state, reason: .thermalCritical, sleep: .auto)
                break
            }
            if let temperature = readings.packTemperatureC,
                temperature >= policy.maxBatteryTemperatureC
            {
                state.consecutiveHotPackReadings += 1
            } else {
                state.consecutiveHotPackReadings = 0
            }
            if state.consecutiveHotPackReadings >= 2, let temperature = readings.packTemperatureC {
                actions = end(&state, reason: .batteryTooHot(temperature), sleep: .auto)
                break
            }
            if readings.thermal == .serious, policy.thermalStop == .serious {
                if state.seriousThermalStarted == nil {
                    state.seriousThermalStarted = now.continuous
                }
                if now.continuous - (state.seriousThermalStarted ?? now.continuous)
                    >= policy.seriousThermalDuration
                {
                    actions = end(&state, reason: .thermalSerious, sleep: .auto)
                    break
                }
            } else {
                state.seriousThermalStarted = nil
            }
            if !readings.onAC {
                guard let battery = readings.batteryPercent else {
                    actions = end(&state, reason: .batteryUnreadable, sleep: .auto)
                    break
                }
                if battery <= session.floorPercent {
                    state.consecutiveFloorReadings += 1
                } else {
                    state.consecutiveFloorReadings = 0
                }
                if state.consecutiveFloorReadings >= 2 {
                    actions = end(&state, reason: .batteryFloor(session.floorPercent), sleep: .auto)
                    break
                }
            } else {
                state.consecutiveFloorReadings = 0
            }
            if now.continuous >= session.deadlineContinuous {
                actions = end(&state, reason: .deadline, sleep: .auto)
                break
            }
            guard var updated = state.session else { break }
            if !updated.deadlineWarningSent,
                updated.deadlineContinuous - now.continuous <= policy.warnBefore
            {
                let warning = WarningKind.deadline
                updated.deadlineWarningSent = true
                actions += [.warn(warning), .emit(.warning(warning))]
            }
            if !updated.floorWarningSent,
                !readings.onAC,
                let battery = readings.batteryPercent,
                battery > updated.floorPercent,
                battery <= updated.floorPercent + policy.warnFloorGap
            {
                let warning = WarningKind.batteryFloor(
                    current: battery, threshold: updated.floorPercent)
                updated.floorWarningSent = true
                actions += [.warn(warning), .emit(.warning(warning))]
            }
            state.session = updated

        case .extend(let seconds, let generation):
            guard var session = currentSession(&state, generation: generation),
                session.status == .active,
                seconds.isFinite, seconds > 0
            else {
                return Transition(state: state, actions: [.inactive])
            }
            let extendedDeadline = min(
                session.deadlineContinuous + seconds, session.maximumDeadlineContinuous)
            guard extendedDeadline > session.deadlineContinuous else {
                let refusal = Refusal.policyMaximum(
                    requested: Int(
                        (session.deadlineContinuous - session.startedContinuous + seconds).rounded(
                            .up)),
                    maximum: Int(
                        (session.maximumDeadlineContinuous - session.startedContinuous).rounded(
                            .down))
                )
                return Transition(state: state, actions: [.refuse(refusal)])
            }
            session.deadlineContinuous = extendedDeadline
            session.endsAt = now.wall.addingTimeInterval(extendedDeadline - now.continuous)
            session.deadlineWarningSent = false
            state.session = session
            state.consecutiveFloorReadings = 0
            actions = [.emit(.stateChanged(.active))]

        case .stop(let origin, let sleep, let generation):
            guard let session = state.session, session.generation == generation,
                session.status == .active
            else {
                return Transition(state: state, actions: [.inactive])
            }
            actions = end(&state, reason: .stopped(origin), sleep: sleep)

        case .interrupt(let reason, let sleep, let generation):
            guard let session = state.session, session.generation == generation,
                session.status == .active
            else {
                return Transition(state: state, actions: [.inactive])
            }
            actions = end(&state, reason: reason, sleep: sleep)

        case .endCompleted(let generation):
            guard var session = currentSession(&state, generation: generation),
                session.status == .ending,
                let reason = state.lastStopReason
            else {
                return Transition(state: state, actions: [.inactive])
            }
            session.status = .ended
            state.session = session
            actions = [.emit(.ended(reason)), .emit(.stateChanged(.ended))]
        }

        return Transition(state: state, actions: actions)
    }

    /// True only when automatic end should request sleep. Unknown lid state fails safe.
    public static func shouldRequestSleep(policy: SleepPolicy, readings: Readings) -> Bool {
        switch policy {
        case .auto: readings.lid == .closed && readings.deskMode == false
        case .now: true
        case .never: false
        }
    }

    private static func currentSession(_ state: inout State, generation: UInt64) -> Session? {
        guard let session = state.session, session.generation == generation else { return nil }
        return session
    }

    private static func end(_ state: inout State, reason: StopReason, sleep: SleepPolicy)
        -> [Action]
    {
        guard var session = state.session, session.status == .active else { return [.inactive] }
        session.status = .ending
        state.session = session
        state.lastStopReason = reason
        state.sleepPolicy = sleep
        return [.beginEnd(reason, sleep), .emit(.ending(reason)), .emit(.stateChanged(.ending))]
    }
}
