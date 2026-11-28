# Changelog

## Unreleased

- Add RoostService adapter protocols, `MachineLayout`, `PolicyFile`, on-disk
  records, and the portable `FileStore` (atomic writes, flock, rotating session
  log). RoostTestSupport fakes conform, with flag/sleep/lock fault injection.
- Add the `roost` CLI: `status`, `on`, `extend`, `off`, `log`, `config`,
  `completion`, and `version`, with JSON contracts, FakeDaemon goldens, and
  `just demo`.
- Scaffold the `bbugyi200/roost` repo: Swift package graph with stub sources,
  `justfile` gate, macOS and Linux CI, docs skeleton, `scripts/remote.sh`, and
  `tools.check`.
