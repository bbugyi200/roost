/// macOS-only adapters: IOKit sensors, pmset backend, sleep backend, notifier.
///
/// The `daemon` phase implements these adapters. This file is compiled only on
/// macOS (see `Package.swift`); the portable logic lives in `RoostService`.
public enum RoostDaemon {
    /// Stub marker. Replaced by the adapters in the `daemon` phase.
    public static let stub = true
}
