# Roost architecture

## Ownership

```mermaid
flowchart TB
    subgraph user["User session (bbugyi)"]
        app["Roost.app\nmenu bar, notifications, hooks"]
        cli["roost CLI\nlocal or SSH"]
    end
    subgraph root["Root (launchd)"]
        daemon["roostd run\nsole writer · lease · sensors · end txn"]
        failsafe["roostd failsafe\n60 s, RunAtLoad"]
    end
    subgraph macos["macOS"]
        flag["SleepDisabled\n(pmset flag)"]
        sleep["IOPMSleepSystem"]
        sensors["battery · lid · heat"]
    end
    app <-->|"socket events"| daemon
    cli -->|"socket requests"| daemon
    daemon ==> flag
    daemon ==> sleep
    failsafe -.-> sensors
    failsafe -.-> daemon
```

One owner per file: the installer owns every installed file (binaries, app,
LaunchDaemons, LaunchAgent). chezmoi owns only preferences and the tmux segment.
`roostd` (root) is the only writer of `SleepDisabled`. The menu-bar app and the CLI
are stateless clients. A failsafe job and a boot scrub restore normal sleep if the
daemon dies, hangs, or the Mac restarts. The [shared monitoring study](https://github.com/bbugyi200/dev--research/blob/main/202612/public_monitoring_interfaces/public_monitoring_interfaces.md) explains why the tmux segment displays daemon state without making a health claim.

## End transaction

These steps are idempotent under `/var/db/roost/lock`; the daemon and failsafe share
them:

1. Persist `ending` with its reason and sleep policy.
2. Emit `ending` to subscribers and wait for an app ack: ≤ 8 s, which covers a 5 s
   `on_stop` hook plus the banner; 1 s for critical-thermal, shutdown, and failsafe
   ends, which skip hooks. `RoostCore.EndingPolicy` holds these numbers for both sides.
3. With no ack, post the `osascript` fallback and wait about 1 s more so the banner
   lands before sleep.
4. Run `pmset -a disablesleep 0` and verify `SleepDisabled = No` in the IORegistry.
   Poll for up to 2 s, retrying the write three times. If clear fails, keep `ending`,
   show the red problem state, and retry on later ticks; the failsafe retries too.
5. From fresh readings, decide the sleep outcome. Automatic sleep requires a closed lid
   and `deskMode != true`; the spike found no usable desk-mode signal, so `nil` is not
   treated as active desk mode. An open or unknown lid never triggers forced sleep.
   Append the log row, mark the record `ended` with the verified-clear state, and delete
   it, all before releasing the lock.
6. After the lock is released, request sleep only for the `requested` outcome. Watch for
   the will-sleep message and retry at 5, 15, and 30 s while the lid remains closed. A
   will-sleep message or changed `SleepWakeUUID` marks the row `confirmed`; the next
   powered-on event adds `woke_at`. The one-shot failsafe makes only one sleep request.

A record found as `ended` is deleted without another sleep request. This makes retries
and crash recovery safe from duplicate sleep requests.

For the historical analysis of interrupted cleanup and recovery, see the [bounded-session design decisions](https://github.com/bbugyi200/dev--research/blob/main/202611/mac_closed_lid_awake_sessions/mac_closed_lid_awake_sessions__final.md).

## Machine layout (written only by `roost install`)

| Path                                                     | Owner / mode   | Purpose                                                      |
| -------------------------------------------------------- | -------------- | ------------------------------------------------------------ |
| `/usr/local/bin/roost`                                   | root:wheel 755 | CLI (root-owned, so `sudo`'s `secure_path` finds it)         |
| `/usr/local/libexec/roost/roostd`                        | root:wheel 755 | daemon and failsafe binary                                   |
| `/Applications/Roost.app`                                | root:wheel 755 | menu-bar app (`app` phase)                                   |
| `/Library/LaunchDaemons/com.bbugyi.roostd.plist`         | root:wheel 644 | `roostd run`, `KeepAlive`, `RunAtLoad`                       |
| `/Library/LaunchDaemons/com.bbugyi.roost-failsafe.plist` | root:wheel 644 | `roostd failsafe`, `StartInterval 60`, `RunAtLoad`           |
| `~bbugyi/Library/LaunchAgents/com.bbugyi.roost.plist`    | owner 644      | app at login, `KeepAlive {SuccessfulExit: false}`, Aqua only  |
| `/Library/Application Support/Roost/policy.json`         | root:wheel 644 | root-enforced `max_duration`, `min_floor`, `owner_uid`       |
| `/var/db/roost/{session.json,heartbeat,log.jsonl,lock}`   | root 644/600   | lease record, liveness, session history, mutation lock       |
| `/var/run/roost/{roostd.sock,status,failsafe}`           | root           | socket (peer-checked), one-line status for tmux, failsafe stamp |

`RoostCore.MachineLayout` is the source of those paths (plus the CLI and
`roostd` binaries and the labels `com.bbugyi.roostd` /
`com.bbugyi.roost-failsafe`). Every component takes a root-directory override so
tests run under a temp dir. The daemon ignores `ROOST_SOCKET`; only clients honor
it.

`roost install` and `roost uninstall` are plan-hashed: observe the on-disk bytes,
mode, and owner, then plan, diff, apply, and verify. The hash covers every
desired file (including every file under `Roost.app`) and the ordered action
list with launchd domains. Install writes the system half plus, for a
non-root owner, the atomic `/Applications/Roost.app` replace and the owner's
`gui/<uid>` LaunchAgent; a root owner skips the app half. Uninstall ends any
session, boots out the agent, removes the app and its plist, and verifies the
flag clear before it boots out the failsafe job.
When an installed policy names a different previous owner, install and uninstall
also boot out that owner's agent and remove its LaunchAgent plist.

## Adapter protocols

`RoostService` talks to the machine through `Sendable` seams:
`SessionClock`, `SensorSource`, `FlagBackend`, `SleepBackend`,
`DisplaySleeper`, `FallbackNotifier`, `ServiceControl`, `SSHSessionSource`,
`HostResolver`, and `ServiceLogger`. Portable tests inject
`RoostTestSupport` fakes. The macOS-only `RoostDaemon` target implements these
seams with IOKit/IOPS sensors, fixed-argv `pmset`, IOPM sleep and power
notifications, `launchctl` controls, `utmpx` SSH sessions, and an `osascript`
fallback. Its sensor and power-event sources run on dedicated run-loop threads;
`roostd run` starts the portable runtime, while `failsafe` performs one recovery
pass. `roostd probe --json` reads sensors, the console user, SSH sessions, boot
ID, and raw IORegistry values without writing state. `roostd version` shares the
CLI's version constant. `SystemClock` is portable: `mach_continuous_time` on
Darwin and `CLOCK_BOOTTIME` on Linux, so continuous time includes sleep.

## On-disk formats

All files are UTF-8 JSON or text. Every JSON object carries `"schema_version": 1`.
Writes are atomic: a temp file in the same directory, `fsync`, `rename`, then
`fsync` the directory. `FileStore` (portable) owns the record, heartbeat, status
line, rotating session log, and `flock` lock. A leftover temp file is ignored.
A corrupt `session.json` is copied to `session.json.corrupt-<epoch>` and reported
as "a record exists" rather than crashed on.

| File | Mode | Format |
| ---- | ---- | ------ |
| `session.json` | 0644 | Lease record: `id`, `generation`, `owner_uid`, `origin` (wire form), `started_at`, `ends_at`, `max_ends_at` (ISO 8601 UTC), continuous deadlines, `floor_pct`, `status` (`arming` / `active` / `ending` / `ended`), `boot_id`, warning flags, and once ending: `reason_code`, `reason`, `sleep_policy`, `sleep` |
| `heartbeat` | 0644 | `{pid, boot_id, wall_epoch, continuous, generation}`, rewritten every 5 s |
| `log.jsonl` (+ `log.jsonl.1`) | 0644 | One row per finished session. Rotate at 1 MiB, keeping one old file. Newest-first reads walk the current file then the rotated file. The newest row can be rewritten for `woke_at`. |
| `lock` | 0600 | `flock` target for every mutation; acquire with a timeout. The lock fd is never inherited. |
| `status` | 0644 | `off\n` or `on <remaining_s> <ends_at_epoch> <normal\|ending\|problem>\n` |
| `failsafe` (in `/var/run/roost`) | 0644 | `<epoch_s> <action> <exit_code>\n`, rewritten by every scheduled `roostd failsafe` pass (not `--force`), only when `/var/run/roost` already exists. `roost doctor` calls the failsafe stale after 150 s. |
| `policy.json` | 0644 | `{max_duration_s, min_floor_pct, owner_uid}`, clamped to the hard bounds (≤ 24 h, ≥ 5%). Missing or unreadable policy yields built-in defaults with `owner_uid = nil` (root only) and problem `policy_missing`. |

`reason_code` values: `deadline`, `battery_floor`, `battery_unreadable`,
`thermal_critical`, `thermal_serious`, `battery_too_hot`, `stopped`, `rebooted`,
`shutdown`, `logout`, `external_flag_change`, `flag_state_unknown`,
`failsafe_recovery`, `uninstall`.

`sleep` outcomes: `confirmed`, `requested`, `skipped_lid_open`,
`skipped_lid_unknown`, `skipped_desk`, `skipped_policy` (`never`), `failed`.

## Socket server, dispatcher, and runtime

`UnixSocketServer` is concurrent and streaming: each accepted connection runs on
its own dispatch work item (at most 32 live; extras are closed), and a
connection serves any number of requests, so `subscribe` and `ack` can share
one. The 64 KiB line cap, the v1 version check, and `SO_NOSIGPIPE` /
`MSG_NOSIGNAL` still hold. The socket is `0666` inside the `0755`
`/var/run/roost`. `UnixSocketClient.stream` uses the 1 s connect timeout and a
15 s inter-line read timeout: ticks arrive every 5 s, so silence means a hung
daemon.

`Dispatcher` is peer-checked: `getpeereid` uid must be 0 or `policy.owner_uid`,
else every op gets `unauthorized`. `sleep: "never"` and `reason: "uninstall"`
are root-only. Mutating ops and `status` go through one serial queue; `ack`
bypasses it, so an end transaction waiting for an ack can never deadlock. `on`
resolves `ssh{ip}` through `HostResolver` before storing it. `off` replies with
the ending snapshot before the end transaction runs off the op queue. `extend`
goes through the engine, which applies the cap anchored at start. Every response
carries a full `StateSnapshot`: projection over a 10-minute discharge ring,
`ssh_sessions`, `last` from the newest log row, and `problem`.

`DaemonRuntime` ticks every 5 s and on sensor change (debounced 250 ms): fresh
readings, `Engine.step`, warnings with ack (1 s) and fallback, `beginEnd` into
the end transaction, heartbeat and status-file writes, and a `state` push to
subscribers. `started` carries `need_ack` (1 s, then the fallback); `ending`
waits up to 8 s, or 1 s for critical-thermal and shutdown ends. On each
open→closed transition during an active session it calls `displaySleepNow`
once and emits `lid`. SIGTERM ends with `shutdown` / `never` on the 1 s
budget, then exits 0. A console uid changing away from the owner ends with
`logout`. Startup ensures directories, runs recovery, seeds the engine, then
listens; a stale socket is replaced.

Additive v1 fields (still v1): `off` accepts `sleep: "never"` and
`reason: "uninstall"` from root peers only. `SessionLogEntry` and
`LastSessionSnapshot` gain `id`, `origin`, `reason_code`, `sleep`, and
`woke_at`; `slept` stays and means `sleep == "confirmed"`. `StateSnapshot`
gains an optional `problem {code, message, hint}` (`foreign_flag`,
`clear_failed`, `flag_unknown`, `policy_missing`). `subscribe` streams a
`state` event first, then one per tick plus `started`, `warning`, `lid`,
`ending`, `ended`, and `problem` events; `started`, `warning`, and `ending`
carry `event_id` with `need_ack`, answered by `ack` on any connection.

The portable `RoostAppModel` target depends only on Foundation-backed
`RoostCore` and `RoostIPC`. Its pure reducer turns subscribe responses, user and
notification actions, authorization changes, and timer inputs into effects for
socket requests, notification posts, acknowledgements, reconnects, and the
lid-close sound. Status-item and panel presenters return fully formatted values.
The macOS `RoostApp` target owns the accessory application, status item, and lazy
transient popover. A background socket stream feeds the reducer on the main actor;
short requests use separate connections. Reconnects back off from 0.5 seconds to
5 seconds, including while the daemon socket is absent, and the panel only ticks
once per second while open during a session. A minute-boundary refresh keeps the
closed panel's status-item countdown current. Closing the popover releases its
hosting controller. First-run dismissal and the first successful session persist
in `UserDefaults`; quitting is blocked while a session is active or ending.
`Roost --render-gallery` draws those presenters through the same SwiftUI panel
and `StatusItemArt` images used by the live app, writing `docs/gallery`.
Notifications, acknowledgements, and the lid-close sound are described in
[App notifications](#app-notifications).

Additive v1 event details (all optional, so older clients and daemons continue to
decode): `ending` includes `reason_code`, `reason`, and `sleep_expected`, computed
from fresh readings when emitted; `ended` includes `reason_code`, `reason`, and
the recorded `sleep` outcome; `warning` includes `warning` (`deadline` or
`battery_floor`), `battery_pct`, and `threshold_pct` (the floor plus warning gap
for a battery warning). The CLI and app share the `StateSnapshot.isEndingSoon`
predicate.

## App notifications

`Roost.app` turns the ackable `subscribe` events into `UNUserNotificationCenter`
banners. It acknowledges an event only when its banner can reach the owner, so the
daemon's osascript fallback fires exactly when the app cannot deliver.

1. **Event.** roostd broadcasts `started`, `warning`, or `ending` with an `event_id` and
   `need_ack`, then waits its budget: 1 s for `started` and `warning`; 8 s for `ending`,
   or 1 s for critical-thermal, failsafe, and shutdown ends.
2. **Plan.** The reducer's `NotificationPlanner` maps the event to a request id
   `<TYPE>-<session_id>[-<warning kind>]`, a category, the `RoostCore.Copy` title and
   body, the default sound, thread `roost`, and `userInfo {session_id, event_id}`. A
   request id that is already pending or delivered never posts twice.
3. **Post.** The app adds the request at once, off the main actor, then reads fresh
   notification settings and feeds both results back to the reducer.
4. **Ack.** The reducer sends `ack {event_id}` on a separate short connection only when
   the add succeeded **and** authorization is `authorized` or `provisional`. A failed
   add, `not_determined`, or `denied` never acks. For `ending`, the ack also waits for
   the `on_stop` hook to finish (see [Hooks](#hooks)), so the hook lands before sleep.
5. **Fallback.** Without an ack inside the budget, roostd posts the same `Copy` text
   through osascript in the owner's GUI session (attributed to Script Editor). A banner
   is never lost, and once the app is authorized it is never duplicated. `ended` posts
   nothing, because the STOP banner went out at `ending`.

Categories and actions; every action request carries `origin: notification`:

- `START`, for `started`: **+30 min** (`EXTEND_30`) sends `extend {by_s: 1800}`, and
  **Stop** (`STOP`, destructive) sends `off {sleep: auto}`.
- `WARN`, for `warning`: **+30 min** (`EXTEND_30`) sends `extend {by_s: 1800}`, **+1
  hour** (`EXTEND_60`) sends `extend {by_s: 3600}`, and **Stop** (`STOP`) sends
  `off {sleep: auto}`.
- `STOP`, for `ending`: no actions.

A click on a banner (the default action) activates the app and opens the popover at the
status item; a dismissal does nothing. Panel buttons send their requests with
`origin: menu` (**Stop & Sleep** sends `off {sleep: now}`). roostd resolves an `off`
origin into the stop reason ("Stopped from a notification." or "Stopped from the menu
bar."); `extend` ignores the origin.

Notifications run only in the bundle context — `com.bbugyi.roost` launched from
`Roost.app` — because `UNUserNotificationCenter` traps elsewhere. Outside it, every post
reports failure, so the fallback fires. The delegate is set and the three categories are
registered in `applicationWillFinishLaunching`, so a click that launches the app still
arrives. `willPresent` shows the banner, list entry, and sound. Authorization is read at
launch, on activation, on panel open, and after every post. Only the first-run card's
**Allow notifications** button calls `requestAuthorization([.alert, .sound])`; nothing
prompts on its own. `Roost --notification-status [--json]` prints
`{schema_version: 1, bundle_id, authorization, alert_style, sound_enabled}` and exits
without a status item, so it is safe while the app runs.

A `lid` event during an active session plays the `Tink` system sound at the system
volume when `lid_close_sound` is on, at most once per 10 s. The sound is loaded at
launch; the first play in a process can stall briefly while CoreAudio warms up, and each
play logs its duration.

## Hooks

`[hooks]` in `~/.config/roost/config.toml` holds three shell commands. `Roost.app`
runs them as the user; root never executes user-supplied text.

| Hook | Event | Holds the ack | Skipped for |
| ---- | ----- | ------------- | ----------- |
| `on_start` | `started` | no | — |
| `on_warn` | `warning` (deadline or battery) | no | — |
| `on_stop` | `ending` | yes | `thermal_critical`, `shutdown`, `failsafe_recovery` |

The portable `HookPlanner` (in `RoostAppModel`) turns an ackable event plus its
notification plan into a `HookRun`; the reducer emits `runHook` once per event id
alongside the banner post. `HookRunner` runs `/bin/zsh -lc <command>` with stdin,
stdout, and stderr on `/dev/null` and the app's environment plus:

| Variable | Value |
| -------- | ----- |
| `ROOST_EVENT` | `start`, `warn`, or `stop` |
| `ROOST_REASON` | `started`; the warning kind (`deadline`, `battery_floor`); or the stop `reason_code` |
| `ROOST_TITLE`, `ROOST_MESSAGE` | the banner's title and body |
| `ROOST_ENDS_AT` | the session end, ISO 8601 UTC |
| `ROOST_REMAINING` | whole seconds left |
| `ROOST_ORIGIN` | who started the session (`menu`, `cli`, `notification`, `ssh{host}`) |
| `ROOST_BATTERY` | battery percent, or empty when unreadable |
| `ROOST_SESSION_ID` | the session id |
| `ROOST_SLEEP_EXPECTED` | `stop` only: `1` when the Mac sleeps right after |

Each hook gets 5 s (`EndingPolicy.hookTimeout`); then the shell gets SIGTERM and,
0.5 s later, SIGKILL. For `ending`, the reducer holds the banner's ack in
`acksAwaitingHooks` until `hookFinished`, so roostd (waiting up to 8 s) clears the
flag and sleeps only after `on_stop` returns. An urgent end skips hooks because its
1 s budget cannot fit one. A slow or failing hook never blocks the end: at worst
the ack misses the budget and roostd posts its osascript fallback.

## Doctor and drill

`roost doctor` gathers `DoctorFacts` once through read-only, fixed-argv probes
(`launchctl print`, `launchctl print-disabled system`, `ioreg`, `ps`, `defaults`,
the Tailscale CLI with `TERM=dumb`, `Roost --notification-status --json`, and
`sysadminctl -screenLock status`), each with a timeout, then evaluates checks as a
pure function of those facts, so the screen is golden-tested on Linux.

`roost drill` refuses `--yes`, a non-TTY stdin or stdout, and SSH. It requires
the typed host name, runs doctor (without Proof) as preflight, arms a 180 s
session with `origin: cli`, and polls `status` every 2 s; the poll loop simply
pauses while the Mac sleeps. Afterwards it reads the session's log row (waiting up
to 60 s for the sleep outcome and `woke_at`) and the `pmset -g log` `Sleep` and
`Wake` rows, asks about the lock screen, and appends a `DrillAttestation` to
`~/.local/state/roost/drills.jsonl` (`$XDG_STATE_HOME` honored). Doctor's Proof
section reads the newest line and calls it stale once `macOS` changes.
