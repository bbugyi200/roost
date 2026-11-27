/// Fakes and the FakeDaemon scripted v1 server for tests and `just demo`.
///
/// The `core` phase implements `FakeClock`, sensor/flag/sleep/store/notifier
/// fakes, and `FakeDaemon`. Until then this target is a stub.
public enum RoostTestSupport {
    /// Stub marker. Replaced by the fakes in the `core` phase.
    public static let stub = true
}
