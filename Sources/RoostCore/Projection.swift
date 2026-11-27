import Foundation

public struct BatterySample: Equatable, Sendable {
    public var continuousTime: TimeInterval
    public var percentage: Double
    public var onAC: Bool

    public init(continuousTime: TimeInterval, percentage: Double, onAC: Bool = false) {
        self.continuousTime = continuousTime
        self.percentage = percentage
        self.onAC = onAC
    }
}

public struct FloorProjection: Equatable, Sendable {
    public var reason: String
    public var at: Date
    public var secondsRemaining: TimeInterval

    public init(reason: String = "battery_floor", at: Date, secondsRemaining: TimeInterval) {
        self.reason = reason
        self.at = at
        self.secondsRemaining = secondsRemaining
    }
}

public enum BatteryProjection {
    /// Fits a line to recent discharging samples. Sparse or charging data produces no estimate.
    public static func estimateFloor(
        samples: [BatterySample],
        floorPercent: Double,
        nowContinuous: TimeInterval,
        nowWall: Date,
        lookback: TimeInterval = 10 * 60,
        minimumSpan: TimeInterval = 2 * 60,
        minimumSamples: Int = 3
    ) -> FloorProjection? {
        let boundedLookback = min(max(lookback, 0), 10 * 60)
        let boundedSpan = max(minimumSpan, 2 * 60)
        let recent =
            samples
            .filter {
                !$0.onAC && $0.continuousTime <= nowContinuous
                    && $0.continuousTime >= nowContinuous - boundedLookback
            }
            .sorted { $0.continuousTime < $1.continuousTime }
        guard recent.count >= max(minimumSamples, 3),
            let first = recent.first, let last = recent.last,
            last.continuousTime - first.continuousTime >= boundedSpan
        else { return nil }

        let origin = first.continuousTime
        let xs = recent.map { $0.continuousTime - origin }
        let ys = recent.map(\.percentage)
        let meanX = xs.reduce(0, +) / Double(xs.count)
        let meanY = ys.reduce(0, +) / Double(ys.count)
        let numerator = zip(xs, ys).reduce(0.0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        let denominator = xs.reduce(0.0) { $0 + pow($1 - meanX, 2) }
        guard denominator > 0 else { return nil }
        let slope = numerator / denominator
        let estimatedNow = meanY + slope * (nowContinuous - origin - meanX)
        guard slope < 0, estimatedNow > floorPercent else {
            return nil
        }
        let remaining = (floorPercent - estimatedNow) / slope
        guard remaining.isFinite, remaining > 0 else { return nil }
        return FloorProjection(
            at: nowWall.addingTimeInterval(remaining),
            secondsRemaining: remaining
        )
    }
}
