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

Global options: `--ascii`, `--color auto\|always\|never`, `-v/--verbose`.
Machine output: `-j/--json` emits `{"schema_version": 1, …}`.

`install`, `uninstall`, `doctor`, and `drill` arrive in later phases. They are
not stubbed.

## Output

Calm, exact, quick to read. Glyphs are `● ○ ✓ ⚠ ✗ →`, with ASCII fallbacks
`* - ok !! xx ->` for `--ascii`, `TERM=dumb`, or a non-UTF-8 locale. Color
carries meaning only: green for on, amber for ending soon, red for a problem,
dim for secondary text. `--color`, `NO_COLOR`, and `CLICOLOR_FORCE` are
honored. Pipes never get ANSI unless `--color always` is set.

Exit codes: `0` success, `1` operational failure or refusal, `2` usage.

`status --watch` streams until the daemon closes the connection or goes
silent: silence longer than 15 s exits 1. Identical consecutive states print
once. A `problem` snapshot gains a red `✗ <message>` / `→ <hint>` footer.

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
