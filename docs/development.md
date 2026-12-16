# Roost development

## Gate

`just check` is the gate. On Linux it covers the portable targets; on macOS it covers
all targets. After every push to `main`, watch the exact-SHA GitHub Actions run to
green with `/sase_monitor`, as for nut.

## Linux (athena)

athena has Swift 6.0.3 for Linux at `/usr/bin/swift`, so portable targets
(`RoostCore`, `RoostIPC`, `RoostAppModel`, `RoostService`, `RoostCLI`, `roost`,
`RoostTestSupport`, `roost-fakedaemon`) build and test there. The macOS-only targets (`RoostDaemon`,
`roostd`, `RoostApp`) are declared inside `#if os(macOS)` in `Package.swift`, so plain
`swift build` and `swift test` on Linux cover exactly the portable set with no extra
flags. `swift format` ships with the toolchain; no separate install is needed.

```sh
just check    # fmt + build + test
just run -- status
just demo on
just demo ending-soon
ROOST_UPDATE_GOLDENS=1 just test   # refresh CLI snapshot goldens
ROOST_UPDATE_GOLDENS=1 swift test --filter AppModelTests.presentersMatchPortableGolden
```

`just demo <scenario>` starts `roost-fakedaemon` on a temporary socket and runs
the CLI against it through `ROOST_SOCKET`. Extra arguments after the scenario
are forwarded to `roost` (default `status`).

`RoostAppModelTests` exercise the reducer, notification planner and ack rule,
connection backoff, presenters, and the `session-cycle` FakeDaemon scenario. Its
portable presenter text golden covers every panel and status-item fixture.

## macOS

`just check` is the full gate on the Mac too. Under Command Line Tools only,
`just test` adds `-F` and `rpath` flags for
`/Library/Developer/CommandLineTools/Library/Developer/Frameworks` (Testing)
and `/Library/Developer/CommandLineTools/Library/Developer/usr/lib`
(`lib_TestingInterop`), only when `xcode-select -p` points at CLT. macOS tests
also run in the macOS CI job, which uses the same gate. The CI job also runs
`roostd probe --json`, validates the schema and unknown VM lid reading, and
confirms the `SleepDisabled` IORegistry line did not change. The probe is
read-only and does not require root. The Mac may not have `just`, so remote
steps use repo scripts, not recipes.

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

## Menu-bar app dev loop

Use a temporary socket and `roost-fakedaemon --scenario session-cycle`; never point a
development app at the real daemon socket. Launch the staged `Roost.app` in the Mac's
GUI session with `open -n --env ROOST_SOCKET=<socket> <staged>/Roost.app`. The fake
streams state, start, warning, lid, ending, and end events every five seconds, and
prints one `ack <event_id>` line on stdout for each acknowledgement it receives. Stop
the fake for more than ten seconds, then restart it on the same socket to check the
problem badge, reconnect backoff, and recovery. Inspect the app log with:

```sh
/usr/bin/log show --info --last 3m --style compact \
  --predicate 'subsystem == "com.bbugyi.roost" && category == "app"'
```

Use `/usr/bin/log`: in zsh, `log` is a builtin. The app logs at info level, so `--info`
is required. It logs each received event and request, connection changes, entry into
or exit from the problem state, notification category registration, the authorization
status, each `posting notification <id>` and its `added=… authorization=…` result,
each `acknowledging daemon event <id>`, and each lid sound with its duration.

Development runs never request notification authorization. Only a human click on the
first-run card's **Allow notifications** button does that. So an unauthorized
dev loop must show every START, WARN, and STOP post attempted and **zero** acks, in both
the app log and the fake's stdout; the daemon's osascript fallback covers delivery.
With `lid_close_sound` on, which is the default, each fake `lid` event plays the `Tink`
sound.

`Roost.app/Contents/MacOS/Roost --notification-status [--json]` prints the bundle's
notification settings (`schema_version`, `bundle_id`, `authorization`,
`alert_style`, `sound_enabled`) and exits. It works over SSH and while the app runs.
Outside the bundle it refuses, because `UNUserNotificationCenter` traps there.

The first-run card is available on first launch. Its dismissal and the first successful
session are kept in `UserDefaults` (`com.bbugyi.roost`, key `roost.firstRunDone`).
Because a session-cycle start counts as a successful session, reset the key after a dev
loop, so the installed app still shows the card:

```sh
ssh mac defaults delete com.bbugyi.roost roost.firstRunDone
```

The panel hosting controller is released when the transient popover closes. Quit after
the fake reports an off state; while its snapshot says a session is active or ending,
the app ignores Quit.

## Bundling

`packaging/Info.plist.in` is the bundle template (`com.bbugyi.roost`,
`LSUIElement`, `@VERSION@` from `RoostCore.version`, `@BUILD@` from
`git rev-list --count HEAD`). `scripts/bundle.sh --bin-dir DIR [--out DIR]
[--build N] [--sign auto|adhoc|local]` assembles `Roost.app` next to `roost`
and `roostd` in the release bin dir (the installer's `--from`), runs
`plutil -lint`, signs, and verifies with `codesign --verify --strict`. It
prints `bundle <path> signed <adhoc|Roost Local> cdhash <hash>`.
`just bundle` (macOS) builds release and bundles. `scripts/remote.sh build mac`
also bundles on the host and prints `staged <host>:<dir>/roost`,
`…/roostd`, `…/Roost.app`, and `from <host>:<dir>`.

## Signing

`auto` (the default) signs with the `Roost Local` identity when its dedicated
keychain exists, otherwise ad-hoc. `--sign adhoc|local` forces one.
`codesign` has no `--keychain` flag: it finds identities through the user
keychain search list, so local signing prepends the dedicated keychain to that
list transiently (trap-restored, even on failure) and `cert.sh` itself never
touches the list. Ad-hoc is the default path. CI proves both paths: it bundles
ad-hoc, then re-signs a copy with the temp `Roost Local` identity and asserts
`Authority=Roost Local`.

**Ad-hoc keeps the notification grant across rebuilds.** On the MacBook
(macOS 26.5, build 25F71), roost `d1acf89` was bundled ad-hoc three times with
only `CFBundleVersion` changed, then installed in order with `roost install`:

| Build | CDHash | `Roost --notification-status --json` after install |
| --- | --- | --- |
| 38 | `5fd14e3399c07af6d951afd7b47bfd96ddefc71d` | `authorized`, `alert` (after Bryan allowed it once) |
| 39 | `a77977513f8ade2c0e14a84dc582bfe86c3ce072` | `authorized`, `alert`, no new prompt |
| 40 | `03ff6024bfb780fc9abc243fbdaba800c0d7968e` | `authorized`, `alert`, no new prompt |

On this macOS the grant followed the bundle ID (`com.bbugyi.roost`) through
three different cdhashes, so ad-hoc stays the default and `just cert` with
`--sign local` is only a fallback. Re-run the
two-rebuild check if a later macOS starts prompting again after a reinstall.

On macOS 26 the per-app setting is System Settings › Notifications › Roost ›
**Alert Style**: **Persistent** is the alert style (`alert_style: alert`, banners
stay until acted on) and **Temporary** is the banner style
(`alert_style: banner`). There is no option named "Alerts".

## Cert

`scripts/cert.sh` (`just cert`) is idempotent. It creates a self-signed
`Roost Local` code-signing certificate (RSA 2048, codeSigning EKU, 10 years)
and imports it into `~/Library/Keychains/roost-signing.keychain-db` with
`-T /usr/bin/codesign`, plus `set-key-partition-list` and no-auto-lock
`set-keychain-settings`. The password lives in
`~/Library/Application Support/Roost/signing/keychain.pass` (0600) and is
never printed. It adds no trust settings and never touches the keychain search
list. Overrides for tests: `ROOST_SIGNING_KEYCHAIN`,
`ROOST_SIGNING_PASSWORD_FILE`. Never run it on Bryan's Mac outside the `mac`
phase.

## Icon

`scripts/make-icon.swift` (`just icon`, macOS, runs under CLT) draws the icon
with CoreGraphics/AppKit — twilight-indigo squircle, original bird silhouette
on a closed-laptop bar, amber `#FFC777` pilot light, no SF Symbols — and builds
`packaging/AppIcon.icns` plus `docs/gallery/app-icon.png` (1024 px).

## Gallery

`Roost --render-gallery DIR` is handled before any visible UI or notification
use, then exits. It initializes a prohibited `NSApplication` only so
offscreen `ImageRenderer` / `NSHostingView` drawing can run. It renders every `GalleryFixtures` panel state in
light and dark and every status-item state on light and dark menu-bar strips,
at 2×, plus `README.md`. Materials do not render offscreen, so gallery mode
uses a solid popover-like background; live mode uses the real material.
`just gallery` (macOS) writes into `docs/gallery` by default and preserves
`app-icon.png` from `just icon`. The macOS CI job renders into `$RUNNER_TEMP`,
asserts each expected file is a non-empty PNG, and uploads the directory as
the `roost-gallery` artifact. This is a smoke test, not a pixel diff.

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
The [v0.1.0 supervised follow-through matrix](https://github.com/bbugyi200/dev--research/blob/main/202612/roost_v0_1_0_supervised_followthrough.md) is historical acceptance guidance: closed-lid deadlines, battery-floor behavior, actual sleep, and wake still need supervised evidence on hardware.
Iterate with `gh workflow run e2e.yml --ref <scratch-branch>` (watch with
`/sase_monitor`, never in-turn loops), land on `main`, and watch both
workflows for that SHA to green. Delete scratch branches after landing.
