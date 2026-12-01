# Changelog

## Unreleased

## 0.1.0 — 2026-12-01

Tag `v0.1.0` is `34f613384545eaba7e35a4a68a4724ddc85e431c`.

- Add `roost doctor [-j]`: read-only checks grouped as Install (roostd running,
  the socket answers with a matching version, a fresh heartbeat, a failsafe
  stamp under 150 s old, a readable policy), Sleep override (`SleepDisabled`
  from the IORegistry and whether the session owns it; Amphetamine
  closed-display mode, Power Protect, and LidAwake conflicts), Reachability
  (Remote Login, Tailscale `BackendState`), Notifications (the app's login
  agent, authorization, alert style), Security (an immediate screen lock), and
  Proof (the newest drill, stale after a macOS update). Every `⚠`/`✗` has a
  `→` fix; exit 1 only on `✗`. Probes are fixed-argv, timed out, and never
  need root; checks are a pure function of the gathered facts and are
  golden-tested on Linux.
- Add `roost drill`, the guided closed-lid test for a person at the Mac. It
  refuses `--yes`, a non-TTY stdin or stdout, and SSH; requires typing the
  Mac's name; preflights with doctor; arms a 3-minute session; and after the
  lid opens reads `roost log` and `pmset -g log` to judge held awake, ended by
  the timer, sleep confirmed, and woke on open, then asks about the lock
  screen. The attestation goes to `~/.local/state/roost/drills.jsonl`.
- Add user hooks. Roost.app runs `[hooks] on_start`, `on_warn`, and `on_stop`
  as the user through `/bin/zsh -lc` with `ROOST_EVENT`, `ROOST_REASON`,
  `ROOST_TITLE`, `ROOST_MESSAGE`, `ROOST_ENDS_AT`, `ROOST_REMAINING`,
  `ROOST_ORIGIN`, `ROOST_BATTERY`, `ROOST_SESSION_ID`, and (stop only)
  `ROOST_SLEEP_EXPECTED`, each with a 5 s timeout. The stop banner's ack waits
  for `on_stop`, so the hook lands before sleep. Critical-thermal, shutdown,
  and failsafe ends skip hooks. The app re-reads the config on every ackable
  event. `docs/configuration.md` documents an ntfy phone-notification example.
- Raise roostd's normal `ending` ack budget from 3 s to 8 s (urgent ends stay
  at 1 s). `RoostCore.EndingPolicy` now holds the budgets and the hook-skip
  rule for both roostd and Roost.app.
- Every scheduled `roostd failsafe` pass writes `/var/run/roost/failsafe`
  (`<epoch> <action> <exit>`), only when that directory already exists, so
  doctor can prove the job runs.
- Docs: a README front door (hero image, what it is and isn't, quickstart, for
  agents, safety rules, commands, install and uninstall), new
  `docs/configuration.md` and `docs/troubleshooting.md` (manual recovery with
  `sudo pmset -a disablesleep 0`, and how to read `roost log` and doctor), and
  doctor, drill, and hooks in `docs/cli.md`, `docs/agents.md`, and
  `docs/architecture.md`.
- Fix the first-run notification card so it closes and persists when notification
  delivery is allowed, and hides its authorization button after a denial.
- Fix owner changes in `roost install` and `roost uninstall` to boot out the
  previous owner's LaunchAgent and remove its plist before writing or bootstrapping
  the new owner's agent.
- Correct the `scripts/cert.sh` signing comment: `bundle.sh` temporarily adds its
  dedicated keychain to the search list for identity resolution and restores it.
- Record the signing outcome in `docs/development.md` › Signing: on macOS 26.5
  an ad-hoc build kept its notification grant (`authorized`, `alert`) across
  two consecutive rebuilds and reinstalls with new cdhashes, so ad-hoc stays
  the default and `just cert` with `--sign local` stays a fallback. Name the
  macOS 26 setting **Alert Style: Persistent** (alert) or **Temporary**
  (banner).
- Add Roost.app notifications. In the bundle context, the app registers the
  `START`, `WARN`, and `STOP` categories and posts each planned banner. It
  acknowledges an event only after the post succeeds with `authorized` or
  `provisional` authorization, so the osascript fallback covers every other
  case. Banner actions send `extend` or `off` with `origin: notification`, and
  a click opens the panel. Only the first-run **Allow notifications** button
  requests authorization. A `lid` event plays the `Tink` sound when
  `lid_close_sound` is on. Add `Roost --notification-status [--json]`. The
  `roost-fakedaemon` now prints `ack <event_id>` for each acknowledgement.
- Fix `roost install` hanging forever on a Mac with a GUI session: the
  launchctl seam piped stdout and waited before reading it, so the
  `launchctl print gui/<uid>` domain probe (over 100 KB) filled the pipe and
  deadlocked. Discard stdout and drain stderr before waiting. Fix the macOS CI
  gallery step, which passed `dir=…` as a literal path to `just gallery`.
- Add the live menu-bar app shell: accessory lifecycle and single-instance handling,
  a status item and lazy popover, the live subscribe connection with reconnect backoff,
  recent-session and configuration menu actions, keyboard shortcuts, first-run
  persistence, and bounded UI refresh timers.
- Add the SwiftUI popover panel, composed status-item art, `Roost --render-gallery`,
  `just gallery`, a macOS CI gallery smoke step, and the committed `docs/gallery`
  snapshots for every panel and status-item state in light and dark.
- Extend `roost install` and `roost uninstall` with the app half: the atomic
  `/Applications/Roost.app` replace (`replace_bundle`), the owner's
  `gui/<uid>` LaunchAgent (`com.bbugyi.roost`, `RunAtLoad`,
  `KeepAlive {SuccessfulExit: false}`, Aqua only), and launchd domains on
  every agent action. A root owner skips the app half; a missing
  `--from/Roost.app` refuses with `→ just bundle`; uninstall reuses the
  installed policy's owner without `--owner`. Golden-tested on Linux and
  covered by the `e2e.yml` job, which bundles the app, asserts the agent is
  loaded and removed, and logs informational RSS.
- Add the portable `RoostAppModel` reducer, presenters, notification planner and
  authorization-aware ack rule, fixed gallery fixtures, and a looping
  `roost-fakedaemon --scenario session-cycle` stream. Extend v1 events with
  stop and warning details, share the ending-soon predicate, and correct the
  stop fallback copy when the lid is open.
- Add the Roost.app bundle tooling: `packaging/Info.plist.in`,
  `scripts/bundle.sh` (ad-hoc or Roost Local signing) with `just bundle`,
  `scripts/cert.sh` with `just cert`, the code-drawn app icon
  (`scripts/make-icon.swift`, `just icon`, `packaging/AppIcon.icns`,
  `docs/gallery/app-icon.png`), and `remote.sh` staging of `Roost.app`. Make
  `just check` run `swift test` on the Mac under Command Line Tools, and add
  macOS CI bundle and temp-keychain cert checks.
- Fix `roost status --watch` to print each frame as it arrives instead of
  only after the stream ends.
- Add the macOS `e2e.yml` CI job and `scripts/e2e.sh`: install the release
  build, then exercise on, extend, kill -9 resume, SIGSTOP failsafe recovery,
  off with no forced sleep, and uninstall, with the measured failsafe seconds
  and the safety-rule-3 sleep assertions.
- Add `roost install` and `roost uninstall`: a plan-hashed observe / plan /
  diff / apply / verify installer for the CLI, roostd, both LaunchDaemons, and
  policy, plus session-ending uninstall with a failsafe interlock. The portable
  planner is golden-tested on Linux.
- Implement macOS IOKit/IOPS sensors, pmset flag and display adapters, IOPM sleep
  requests and power notifications, osascript fallback notifications, launchctl
  recovery controls, bounded reverse host lookup, and utmpx SSH-session discovery.
  Wire `roostd run`, `failsafe`, read-only `probe`, and `version`; add AppleScript
  escaping coverage and a macOS CI probe that checks the VM lid and flag read-back.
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
