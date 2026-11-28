# Roost development

## Gate

`just check` is the gate. On Linux it covers the portable targets; on macOS it covers
all targets. After every push to `main`, watch the exact-SHA GitHub Actions run to
green with `/sase_monitor`, as for nut.

## Linux (athena)

athena has Swift 6.0.3 for Linux at `/usr/bin/swift`, so portable targets
(`RoostCore`, `RoostIPC`, `RoostService`, `RoostCLI`, `roost`, `RoostTestSupport`,
`roost-fakedaemon`) build and test there. The macOS-only targets (`RoostDaemon`,
`roostd`, `RoostApp`) are declared inside `#if os(macOS)` in `Package.swift`, so plain
`swift build` and `swift test` on Linux cover exactly the portable set with no extra
flags. `swift format` ships with the toolchain; no separate install is needed.

```sh
just check    # fmt + build + test
just run -- status
just demo on
just demo ending-soon
ROOST_UPDATE_GOLDENS=1 just test   # refresh CLI snapshot goldens
```

`just demo <scenario>` starts `roost-fakedaemon` on a temporary socket and runs
the CLI against it through `ROOST_SOCKET`. Extra arguments after the scenario
are forwarded to `roost` (default `status`).

## macOS

The full gate runs on the Mac the same way (`just check`), plus the macOS CI job.
The CI job also runs `roostd probe --json`, validates the schema and unknown VM
lid reading, and confirms the `SleepDisabled` IORegistry line did not change. The
probe is read-only and does not require root. The Mac may not have `just`, so
remote steps use repo scripts, not recipes.

## Reaching the Mac

Probe with `ssh -o BatchMode=yes -o ConnectTimeout=8 mac true`. If the Mac is
unreachable, ask Bryan to open the lid (`/sase_questions`) or wait with
`/sase_monitor`. Never loop inside your own turn. Run remote commands through
`ssh mac zsh -lc '<cmd>'` to get the login PATH (`/opt/homebrew/bin`,
`/usr/local/bin`).

## Remote builds

`scripts/remote.sh build mac` streams `git archive <sha>` to
`~/.cache/roost/src/<sha>/` on the Mac and builds there in release mode. It prints the
absolute paths of the staged binaries, which is what sudo gates need, because
executables are snapshotted on the target.

```sh
just remote-build mac
ssh mac zsh -lc 'cd ~/.cache/roost/src/<sha> && .build/release/roostd probe --json'
```

## Signing

Try ad-hoc signing first. If notification authorization fails or does not survive two
consecutive rebuilds, the `app` phase documents the self-signed "Roost Local"
keychain outcome here.

## End-to-end job

`.github/workflows/e2e.yml` runs `scripts/e2e.sh` (bash 3.2) on a `macos-26`
runner after a release build. Before install the script stages `min_floor = 5`
in the install owner's config (`~/.config/roost/config.toml`, `/var/root`
when installing with `--owner 0`) so the plan's `on 3m --floor 5` clears
engine validation (hard minimum 5%); no engine rule is changed. It installs
the fresh binaries, then exercises
`on 3m --floor 5`, `extend 1m` plus `kill -9` resume within 30 s, `kill -STOP`
failsafe recovery within 180 s (reporting the measured seconds), `on 2m`
plus `off` with no forced sleep, and `uninstall`. The flag is read only with
`ioreg -r -c IOPMrootDomain -d 1`; the script never writes `SleepDisabled`
directly. The `off` step asserts the newest log row has
`sleep: skipped_lid_unknown`, every row in the job has a `skipped_*` outcome,
`pmset -g log` gained no `Software Sleep` line, and the roostd log stream has
no `IOPMSleepSystem` or `sleepnow` call (safety rule 3). If the console user
is not the runner user, the job installs with `--owner 0` and drives the CLI
through `sudo`. If the runner forbids `disablesleep`, the script skips only
the flag-set assertions and keeps install, recovery, off/log, and uninstall.
Iterate with `gh workflow run e2e.yml --ref <scratch-branch>` (watch with
`/sase_monitor`, never in-turn loops), land on `main`, and watch both
workflows for that SHA to green. Delete scratch branches after landing.
