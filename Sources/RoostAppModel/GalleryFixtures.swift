import Foundation
import RoostCore
import RoostIPC

public enum GalleryFixtures {
    public static let now = ISO8601DateFormatter().date(from: "2026-11-27T19:50:00Z")!
    public static let environment = AppEnvironment(
        now: now, localeIdentifier: "en_US", timeZoneIdentifier: "America/New_York")
    public static let config = Config(defaultDuration: "2h", defaultFloor: 20)
    public static let policy = Policy()

    public static var panelStates: [(String, AppState)] {
        let offSnapshot = StateSnapshot(
            battery: BatterySnapshot(percent: 82, onAC: false), lid: "open", thermal: "nominal",
            last: LastSessionSnapshot(
                startedAt: "2026-11-24T19:00:00Z", endedAt: "2026-11-24T20:47:00Z",
                reason: "Battery reached the 20% floor.", slept: true))
        let active = activeSnapshot(remaining: 6130)
        var custom = base(snapshot: offSnapshot)
        custom.selectedDuration = .custom
        custom.customDurationText = "45m"

        var belowFloor = base(snapshot: offSnapshot)
        belowFloor.snapshot?.battery.percent = 18

        let notInstalled = base(snapshot: nil)
        var notInstalledState = notInstalled
        notInstalledState.connection = .notInstalled

        let on = base(snapshot: active)
        let ending = base(snapshot: activeSnapshot(remaining: 300))

        var problem = base(snapshot: nil)
        problem.connection = .unreachable
        problem.unreachableSince = now.addingTimeInterval(-11)

        var firstRun = base(snapshot: offSnapshot)
        firstRun.firstRunDone = false

        return [
            ("off", base(snapshot: offSnapshot)),
            ("custom-entry", custom),
            ("below-floor", belowFloor),
            ("not-installed", notInstalledState),
            ("on", on),
            ("ending-soon", ending),
            ("problem", problem),
            ("first-run", firstRun),
        ]
    }

    public static var statusStates: [(String, AppState)] {
        let panels = Dictionary(uniqueKeysWithValues: panelStates)
        return [
            ("off", panels["off"]!),
            ("on", panels["on"]!),
            ("ending-soon", panels["ending-soon"]!),
            ("problem", panels["problem"]!),
        ]
    }

    public static func textDump() -> String {
        AppPresenter.textDump(panel: panelStates, status: statusStates)
    }

    private static func base(snapshot: StateSnapshot?) -> AppState {
        AppState(
            connection: .connected, snapshot: snapshot, config: config, policy: policy,
            now: now, localeIdentifier: environment.localeIdentifier,
            timeZoneIdentifier: environment.timeZoneIdentifier, selectedDuration: .twoHours,
            selectedFloor: 20, firstRunDone: true)
    }

    private static func activeSnapshot(remaining: Double) -> StateSnapshot {
        let end = now.addingTimeInterval(remaining)
        return StateSnapshot(
            active: true,
            session: SessionSnapshot(
                id: "gallery-session", startedAt: "2026-11-27T18:30:00Z",
                endsAt: iso(end), remainingSeconds: remaining, floorPercent: 20,
                origin: "ssh{athena}", maxEndsAt: "2026-11-28T03:50:00Z"),
            battery: BatterySnapshot(percent: 61, onAC: false, temperatureC: 31.5),
            lid: "closed", thermal: "nominal",
            projectedEnd: ProjectionSnapshot(reason: "battery_floor", at: "2026-11-27T21:10:00Z"),
            sshSessions: [
                SSHSessionSnapshot(host: "athena", count: 2),
                SSHSessionSnapshot(host: "apollo", count: 1),
            ],
            last: LastSessionSnapshot(
                startedAt: "2026-11-24T19:00:00Z", endedAt: "2026-11-24T20:47:00Z",
                reason: "Battery reached the 20% floor.", slept: true))
    }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
