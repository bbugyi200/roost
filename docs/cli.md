# roost CLI

The `roost` command is a stateless client of `roostd`. It never writes
`SleepDisabled`. Bare `roost` is `roost status` and never arms a session.

## Commands

| Command | What it does |
| --- | --- |
| `roost` / `roost status` | Show whether a session is running |
| `roost status --watch` | Redraw on a TTY; one compact line per change when piped |
| `roost on [WHEN] [-f/--floor PCT]` | Start a session. `WHEN` is `90m`, `2h`, or `until 17:30` |
| `roost extend [DURATION]` | Add time, default `30m`, never past the session cap |
| `roost off [--sleep]` | End the session. `--sleep` sleeps now even with the lid open |
| `roost log [-n N]` | Recent sessions, newest first |
| `roost config show` | Each value and whether it came from built-in defaults, a file, or a flag |
| `roost config path` | Configuration file path (`ROOST_CONFIG` overrides) |
| `roost doctor [-j]` | Check the install, sleep override, reachability, notifications, security, and proof |
| `roost drill` | Guided closed-lid test, at the Mac only (needs a TTY; refuses `--yes` and SSH) |
| `roost completion zsh\|bash\|fish` | Print a completion script |
| `roost version` | Print `roost 0.1.0` |
| `roost install` | Plan-hashed install of the CLI, roostd, both LaunchDaemons, Roost.app, and policy |
| `roost uninstall` | End any session, then remove the app, the system half, and policy |

Global options: `--ascii`, `--color auto\|always\|never`, `-v/--verbose`.
Machine output: `-j/--json` emits `{"schema_version": 1, …}`.

## Doctor

```text
$ roost doctor
 roost doctor · roost 0.1.0 · macOS 26.5 (25F71)

 Install
   ✓ roostd is running · pid 98481
   ✓ the socket answers · roostd 0.1.0 matches this CLI
   ✓ the heartbeat is fresh · 3s ago
   ✓ the failsafe ran 42s ago · every 60s
   ✓ the policy is readable · 8h cap · 10% minimum floor · owner uid 503

 Sleep override
   ✓ SleepDisabled is off · closing the lid sleeps the Mac
   ✓ no other tool overrides lid sleep · Amphetamine: closed-display mode off

 Reachability
   ✓ Remote Login is on
   ✓ Tailscale is running · 100.108.201.99

 Notifications
   ✓ Roost.app is running · pid 43383
   ✓ notifications are allowed
   ✓ the alert style is Persistent

 Security
   ✓ the screen locks immediately

 Proof
   ⚠ no drill on record
     → roost drill   (at the Mac, lid open, on a desk)

 ⚠ 1 warning · 13 ok
```

Every `⚠` and `✗` line is followed by a `→` fix. Doctor exits `1` only when a check
is `✗`; warnings alone exit `0`. It never needs root and never changes anything.

| Section | Checks |
| --- | --- |
| Install | `roostd` loaded and running; the socket answers and the daemon version matches this CLI; the heartbeat is fresh (warn past 20 s, fail past 90 s); the failsafe job is loaded and its stamp is under 150 s old; `policy.json` is readable (warn when its owner is not you) |
| Sleep override | `SleepDisabled` read from the IORegistry, and whether the running session owns it (a flag with no session is foreign: `✗`); conflicts: Amphetamine closed-display mode, Amphetamine Power Protect, LidAwake |
| Reachability | Remote Login (`com.openssh.sshd` enabled); Tailscale `BackendState` is `Running` |
| Notifications | Roost.app's login agent is running; authorization and alert style from `Roost --notification-status` (Persistent is `✓`, Temporary is `⚠`) |
| Security | The screen lock is immediate (`sysadminctl -screenLock status`) |
| Proof | The newest drill passed on the current macOS version; it is stale after an OS update |

[Troubleshooting](troubleshooting.md#reading-roost-doctor) maps each line to its
cause.

`-j/--json` prints `{schema_version: 1, version, os_version, os_build, ok,
counts {ok, warn, fail}, checks [{id, section, status, title, detail, fix}]}` with
stable check ids such as `install.daemon`, `sleep.flag`, and `proof.drill`.

## Drill

`roost drill` is Bryan's guided proof that this Mac holds a closed lid and then
sleeps. Agents never run it. It refuses `--yes`, refuses without a terminal on
stdin and stdout, refuses over SSH (the connection would drop when the Mac sleeps),
and asks you to type the Mac's name.

The [historical acceptance matrix](https://github.com/bbugyi200/dev--research/blob/main/202612/roost_v0_1_0_supervised_followthrough.md) distinguishes automated checks from supervised evidence for the closed-lid deadline, battery floor, sleep, and later wake; it does not report a release pass.

1. **Preflight.** Doctor runs without Proof; any `✗` stops the drill. A running
   session or a closed lid also stops it.
2. **Arm.** A 3-minute session at your default floor.
3. **Close the lid** and wait. The terminal pauses while the Mac sleeps.
4. **Verdict.** After you open the lid, the drill reads the session's `roost log`
   row and `pmset -g log`: held awake with no sleep before the timer, ended by the
   timer, sleep requested and confirmed, woke when the lid opened. Then it asks
   whether the lock screen appeared.
5. **Attest.** One JSON line goes to `~/.local/state/roost/drills.jsonl`
   (`$XDG_STATE_HOME/roost/drills.jsonl` when set). `roost doctor` reads it.

Exit `0` means every step passed; `1` means a refusal or a failed step; `2` is
`--yes`.

## Install and uninstall

```sh
roost install|uninstall [-n/--dry-run] [-j/--json] [-y/--yes] \
  [--expect-plan HASH] [--from DIR] [--owner USER|UID]
```

The flow is observe → plan → diff → apply → verify. The plan hash is sha256
over canonical JSON of every desired file (path, content sha256, mode, uid,
gid, including every file under `Roost.app`) and the ordered action list
(`write`, `remove`, `bootout`, `bootstrap`, `kickstart`, `replace_bundle`;
launchd actions also carry their `system` or `gui/<uid>` domain). A re-run
with nothing to do prints `✓ Already converged` and exits 0.

`--from` defaults to the directory of the running `roost` binary and must
contain `roost`, `roostd`, and `Roost.app` (run `just bundle` or
`scripts/bundle.sh` to stage it). Policy `max_duration` and `min_floor` come
from the owner's `~/.config/roost/config.toml` (via `getpwuid`, never root's
`HOME`), clamped to the hard bounds. Owner resolution is `--owner`, then the
installed policy's `owner_uid` for uninstall, then `SUDO_UID` when root, then
`getuid()`; root without an owner refuses.

The app half installs `/Applications/Roost.app` and the owner's LaunchAgent
`~/Library/LaunchAgents/com.bbugyi.roost.plist` (owned by the owner,
`RunAtLoad`, `KeepAlive {SuccessfulExit: false}`, Aqua only). The bundle is
replaced atomically: the desired tree is written to
`/Applications/.Roost.app.new`, the current tree is renamed aside and back in,
and the old tree is deleted, so the signature survives. The agent is booted
out when loaded and the app or plist changed, then bootstrapped into
`gui/<uid>` with `kickstart -k`; when no `gui/<uid>` domain exists, the plan
says `agent loads at next login` instead. With a root owner the app half is
skipped entirely and the plan says `app skipped · owner is root`.
When the installed policy names a different previous owner, install and uninstall
boot out that owner's agent and remove its LaunchAgent plist.

Non-root `--dry-run` (or a TTY) prints the plan and the exact sudo command,
which always includes `--yes --expect-plan HASH --from DIR --owner UID`.
`--json` prints `{schema_version, plan_hash, converged, owner_uid, changes[],
policy, sudo_argv[]}`. Submit `sudo_argv` through `/sase_sudo`. Never run the
installer any other way. `--expect-plan` refuses on mismatch and prints both
hashes with `→ roost install --dry-run`.

Install refuses while a session is active (`→ roost off`). Uninstall first
sends root `off {sleep: never, reason: uninstall}` over the socket, or
`roostd failsafe --force --reason uninstall` if the socket is dead. If the
flag cannot be verified clear, uninstall stops before touching the failsafe
job and exits 1 with `sudo pmset -a disablesleep 0`. A foreign flag is
reported and left alone. Runtime directories `/var/db/roost` and
`/var/run/roost` are removed last.

## Output

Calm, exact, quick to read. Glyphs are `● ○ ✓ ⚠ ✗ →`, with ASCII fallbacks
`* - ok !! xx ->` for `--ascii`, `TERM=dumb`, or a non-UTF-8 locale. Color
carries meaning only: green for on, amber for ending soon, red for a problem,
dim for secondary text. `--color`, `NO_COLOR`, and `CLICOLOR_FORCE` are
honored. Pipes never get ANSI unless `--color always` is set.

Exit codes: `0` success, `1` operational failure or refusal, `2` usage.

`status --watch` prints each frame as soon as it arrives: in place on a TTY,
one compact line per change when piped. It streams until the daemon closes
the connection or goes silent: silence longer than 15 s exits 1. Ctrl-C
stops the watch. Identical consecutive states print once. A `problem`
snapshot gains a red `✗ <message>` / `→ <hint>` footer.

When the daemon socket is missing, the CLI prints:

```text
 ✗ roost isn't running on this Mac
   → sudo roost install
```

`--json` still prints a valid snapshot with `daemon.reachable: false`.

## Origin

If `SSH_CONNECTION` is set, `roost on` sends `origin` as `ssh{ip}` using the
client address. The daemon or app turns that into a short host name for
"Started from athena".

## Development

`just demo on` and `just demo ending-soon` start `roost-fakedaemon` on a
temporary socket and run the CLI against it through `ROOST_SOCKET`. Snapshot
tests live in `Tests/RoostCLITests/Goldens`. Refresh them with
`ROOST_UPDATE_GOLDENS=1 just test`.
