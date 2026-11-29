# Roost configuration

Roost works with no configuration file. When `~/.config/roost/config.toml` exists
(`ROOST_CONFIG` overrides the path), its values replace the built-in defaults, and
flags such as `roost on 90m --floor 30` override both for one session.

```sh
roost config show    # each value and whether it came from built-in, file, or flag
roost config path    # the file roost reads
```

On Bryan's Mac the file is managed by chezmoi
(`home/dot_config/roost/config.toml`, darwin only) and ships with every key
commented out, so the built-in defaults apply until a line is uncommented.

## Keys

```toml
default_duration   = "2h"
default_floor      = 20        # percent; enforced on battery only
max_duration       = "8h"      # caps a session and every extend; root-enforced
min_floor          = 10        # hard minimum; root-enforced
warn_before        = "10m"
warn_floor_gap     = 5         # warn at floor + 5%
thermal_stop       = "serious" # 2 min at serious, immediately at critical
max_battery_temp_c = 42.0
lid_close_sound    = true

[hooks]                        # run by Roost.app as you, 5 s each, before sleep
on_start = ""
on_warn  = ""
on_stop  = ""
```

| Key | Default | Meaning |
| --- | --- | --- |
| `default_duration` | `"2h"` | Session length when `roost on` gets no `WHEN`, and the panel's preselected chip. Accepts `45m`, `2h30m`, or `until 18:00`. |
| `default_floor` | `20` | Battery percent at which a session on battery ends. Must be within `[min_floor, 95]`. |
| `max_duration` | `"8h"` | Longest session, and the cap for every extend, measured from the session start. |
| `min_floor` | `10` | Lowest floor any session may use. |
| `warn_before` | `"10m"` | When the "ends soon" banner fires before the deadline. An extend re-arms it. |
| `warn_floor_gap` | `5` | The battery warning fires at `floor + warn_floor_gap` while discharging. |
| `thermal_stop` | `"serious"` | `serious` ends a session after 2 minutes at that level; `critical` ends it at once. Only `serious` and `critical` are accepted. |
| `max_battery_temp_c` | `42.0` | A pack temperature at or above this for two readings ends the session. |
| `lid_close_sound` | `true` | Roost.app plays one soft sound when the lid closes during a session. |
| `hooks.on_start` | `""` | Command run when a session starts. |
| `hooks.on_warn` | `""` | Command run for each "ends soon" warning. |
| `hooks.on_stop` | `""` | Command run when a session ends, before the Mac sleeps. |

### Root-enforced policy

`max_duration` and `min_floor` protect the Mac from any client, including remote
agents that run as you. `roost install` copies them into the root-owned
`/Library/Application Support/Roost/policy.json`, clamped to the hard bounds
(at most 24 h, at least 5%), and roostd enforces that file. Editing the config
alone does not raise the cap: re-run `roost install` (it shows the policy diff in
its plan) through `/sase_sudo` or `sudo` at the Mac.

### Syntax

The file is a small TOML subset: `key = value` lines, `#` comments, and one
optional `[hooks]` table. Values are double-quoted strings (JSON escapes, so a
literal `"` is written `\"`), integers, floats, or `true`/`false`. Unknown keys,
duplicate keys, other tables, and invalid durations are errors that name the file
and line. Every `roost` command prints that error and exits `1` until the file
parses; Roost.app keeps its defaults and shows the error in the panel footer.

## Hooks

Hooks let a session reach you somewhere else, for example a phone notification
when a long remote job's session ends. Roost.app runs each hook as you through
`/bin/zsh -lc`, so your login `PATH` applies. roostd never runs hook commands.

- Each hook runs once per event, with stdin, stdout, and stderr on `/dev/null`.
- Each hook gets **5 seconds**. Then its shell gets SIGTERM, and SIGKILL half a
  second later. Keep hooks short, or background long work yourself
  (`… &!` in zsh).
- `on_stop` runs before Roost.app acknowledges the stop, so it finishes before
  roostd clears the flag and the Mac sleeps. roostd waits up to 8 seconds for
  that acknowledgement.
- Ends caused by critical heat, shutdown, or failsafe recovery **skip hooks**:
  those paths have a 1-second budget.
- Roost.app re-reads the file for every started, warning, and stopped event, so
  hook edits apply to the next event without a relaunch.
- If Roost.app is not running (for example, no one is logged in), hooks do not
  run. roostd still posts its fallback banner and enforces every limit.

Every hook sees these variables:

| Variable | Value |
| --- | --- |
| `ROOST_EVENT` | `start`, `warn`, or `stop` |
| `ROOST_REASON` | `started`; for `warn` the kind (`deadline` or `battery_floor`); for `stop` the reason code (`deadline`, `battery_floor`, `stopped`, `thermal_serious`, `battery_too_hot`, `logout`, …) |
| `ROOST_TITLE` | The banner title, for example `Roost is off` |
| `ROOST_MESSAGE` | The banner body, for example `Time is up. Normal sleep is back. Sleeping now.` |
| `ROOST_ENDS_AT` | The session end time, ISO 8601 UTC |
| `ROOST_REMAINING` | Whole seconds left in the session |
| `ROOST_ORIGIN` | Who started the session: `menu`, `cli`, `notification`, or `ssh{host}` |
| `ROOST_BATTERY` | Battery percent, or empty when unreadable |
| `ROOST_SESSION_ID` | The session id (matches `roost log --json`) |
| `ROOST_SLEEP_EXPECTED` | `stop` only: `1` when the Mac sleeps right after, else `0` |

### Example: a phone notification with ntfy

[ntfy](https://ntfy.sh) delivers a push notification to the ntfy phone app for any
HTTP POST to a topic you subscribe to. Pick a long, unguessable topic name.

```toml
[hooks]
on_warn = "curl -fsS -m 4 -H \"Title: $ROOST_TITLE\" -d \"$ROOST_MESSAGE\" https://ntfy.sh/roost-7f3c9a2e"
on_stop = "curl -fsS -m 4 -H \"Title: $ROOST_TITLE\" -d \"$ROOST_MESSAGE\" https://ntfy.sh/roost-7f3c9a2e"
```

`-m 4` keeps `curl` inside the 5-second budget even on a slow network. The same
pattern works for any webhook (Pushover, Slack, Home Assistant): put the command
in a script on your `PATH` and call it from the hook.

```toml
[hooks]
on_stop = "roost-notify-phone"   # ~/bin/roost-notify-phone reads $ROOST_MESSAGE
```

To check a hook without waiting for a session, run it with the variables set:

```sh
ROOST_EVENT=stop ROOST_TITLE="Roost is off" ROOST_MESSAGE="Time is up." \
  zsh -lc 'curl -fsS -m 4 -H "Title: $ROOST_TITLE" -d "$ROOST_MESSAGE" https://ntfy.sh/roost-7f3c9a2e'
```

Hook runs and their exit status are logged by Roost.app:

```sh
log show --last 1h --predicate 'subsystem == "com.bbugyi.roost"' | grep hook
```

## See also

- [Troubleshooting](troubleshooting.md), including how to read `roost doctor` and
  `roost log`.
- [CLI reference](cli.md) for `roost config show` and the per-session flags.
- [Architecture › Hooks](architecture.md#hooks) for how the app holds the stop
  acknowledgement while `on_stop` runs.
