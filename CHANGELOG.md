# Changelog

## Unreleased

- Add the streaming socket server (concurrent connections, multi-request,
  0666 socket), the peer-authenticated dispatcher with acks and fallback, and
  the 5 s daemon runtime (heartbeat, status file, lid handling, SIGTERM,
  logout). Additive v1 fields (`sleep: never`, `reason: uninstall`,
  log/last IDs, problem snapshot) and a streaming, deduplicating
  `status --watch` with problem rendering.
- Add start/end transactions, startup recovery, failsafe decisions, and asynchronous
  sleep retry tracking. Automatic sleep now treats an unavailable desk-mode signal as
  inactive when the lid is confirmed closed.
- Add RoostService adapter protocols, `MachineLayout`, `PolicyFile`, on-disk
  records, and the portable `FileStore` (atomic writes, flock, rotating session
  log). RoostTestSupport fakes conform, with flag/sleep/lock fault injection.
- Add the `roost` CLI: `status`, `on`, `extend`, `off`, `log`, `config`,
  `completion`, and `version`, with JSON contracts, FakeDaemon goldens, and
  `just demo`.
- Scaffold the `bbugyi200/roost` repo: Swift package graph with stub sources,
  `justfile` gate, macOS and Linux CI, docs skeleton, `scripts/remote.sh`, and
  `tools.check`.
