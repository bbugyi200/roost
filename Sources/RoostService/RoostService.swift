/// Portable service orchestration: adapter protocols, durable file store, and
/// (later) start/end transactions, recovery, and failsafe logic.
public enum RoostService {
    /// Session history rotates when `log.jsonl` reaches this size.
    public static let logRotationBytes = 1_048_576
}
