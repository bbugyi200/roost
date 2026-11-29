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
| `roost completion zsh\|bash\|fish` | Print a completion script |
| `roost version` | Print `roost 0.1.0` |
| `roost install` | Plan-hashed install of the CLI, roostd, both LaunchDaemons, Roost.app, and policy |
| `roost uninstall` | End any session, then remove the app, the system half, and policy |

Global options: `--ascii`, `--color auto\|always\|never`, `-v/--verbose`.
Machine output: `-j/--json` emits `{"schema_version": 1, …}`.

`doctor` and `drill` arrive in later phases. They are not stubbed.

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
