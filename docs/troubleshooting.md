# Troubleshooting Roost

Start with `roost doctor`. It is read-only, needs no root, and every `⚠` or `✗`
line is followed by the exact fix (`→ …`). Over SSH, agents use
`ssh mac zsh -lc 'roost doctor --json'`.

## Emergency: the Mac will not sleep with its lid closed

While `SleepDisabled` is set, the kernel refuses every sleep, including its own
low-battery and overheating sleeps. If a Mac stays awake with the lid closed and
no roost session is running (doctor shows `✗ a foreign SleepDisabled flag is on`
or `✗ roost couldn't clear SleepDisabled`, or the menu-bar bird shows a red badge),
clear the flag by hand **at the Mac**:

```sh
sudo pmset -a disablesleep 0
ioreg -r -c IOPMrootDomain -d 1 | grep SleepDisabled   # expect: "SleepDisabled" = No
```

`SleepDisabled` never appears in `pmset -g` output; read it from the IORegistry
as above. Agents never run that `sudo` themselves: they ask Bryan, or submit the
exact argv through a `/sase_sudo` gate with `"machine": "mac"`.

Then close and reopen the lid once to confirm normal sleep is back, and run
`roost doctor`. roostd's failsafe retries a failed clear every 60 s, and the boot
scrub clears the flag after a restart, so this step is only needed when those did
not run (for example, roost was removed by hand).

If the Mac is hot or in a bag: take it out, open the lid, and run the command
above. Roost is for desks, not bags.

## Reading `roost doctor`

| Line | Meaning | Fix |
| --- | --- | --- |
| `✗ roostd isn't loaded` / `✗ the socket is missing` | Roost is not installed, or was half removed | `sudo roost install` (agents: `roost install --dry-run --json`, then `/sase_sudo`) |
| `✗ roostd is loaded but not running`, `✗ the socket doesn't answer`, `✗ the heartbeat is … old` | roostd crashed or hangs. The failsafe ends a session once the heartbeat passes 90 s | `sudo launchctl kickstart -k system/com.bbugyi.roostd` |
| `✗ roostd 0.x doesn't match this CLI` | The CLI and daemon come from different builds | `sudo roost install` from one build |
| `⚠ the failsafe is loaded but hasn't recorded a run` | The installed roostd predates the failsafe stamp, or it has not run since boot | `sudo roost install`, then wait a minute |
| `✗ the failsafe last ran … ago` | launchd stopped running the 60 s job | `sudo launchctl kickstart system/com.bbugyi.roost-failsafe` |
| `✗ the policy is missing or unreadable` | `policy.json` is gone; roostd falls back to defaults and reports `policy_missing` | `sudo roost install` |
| `✗ a foreign SleepDisabled flag is on` | Something other than roost set the flag (another tool, a manual `pmset`). Roost refuses to start and never clears a flag it does not own | See the emergency section above |
| `⚠ Amphetamine's closed-display mode is on`, `⚠ LidAwake is running` | Another tool also keeps a closed Mac awake, without roost's floor or timer | Turn that mode off, or quit the tool |
| `✗ Remote Login is off`, `✗ Tailscale is …` | Agents cannot reach the Mac even while it is awake | System Settings › General › Sharing › Remote Login; `open -a Tailscale` |
| `⚠ notifications aren't allowed yet`, `✗ notifications are off for Roost` | Banners come only from roostd's plain fallback, attributed to Script Editor | Click **Allow notifications** in the Roost panel, or System Settings › Notifications › Roost |
| `⚠ the alert style is Temporary` | Banners vanish after a few seconds | System Settings › Notifications › Roost › Alert Style: **Persistent** |
| `✗ the screen locks … after sleep` | An awake, closed Mac should lock at once | System Settings › Lock Screen › Require password: Immediately |
| `⚠ no drill on record`, `⚠ the last drill ran on an older macOS` | No proof yet on this macOS version | `roost drill` at the Mac |

## Reading `roost log`

```text
$ roost log
   Sun 12:48–12:49 · Stopped from the command line. · did not sleep
   Sun 06:49–06:54 · Time is up. · slept
```

Each row is one finished session, newest first: when it ran, why it ended, and
whether the Mac slept afterwards. `roost log --json` adds the details:

```sh
roost log --json -n 1
```

For what the `sleep` and `woke_at` observations establish, see the [historical supervised follow-through matrix](https://github.com/bbugyi200/dev--research/blob/main/202612/roost_v0_1_0_supervised_followthrough.md).

| Field | Meaning |
| --- | --- |
| `started_at`, `ended_at` | ISO 8601 UTC |
| `origin` | Who started it: `menu`, `cli`, `notification`, or `ssh{host}` |
| `reason_code` | Why it ended (below) |
| `sleep` | What happened after the flag was cleared (below) |
| `woke_at` | When the Mac next woke, recorded after a confirmed sleep |

| `reason_code` | Meaning |
| --- | --- |
| `deadline` | The timer ran out |
| `battery_floor` | On battery at or below the floor for two readings |
| `battery_unreadable` | Battery telemetry failed while on battery (fail closed) |
| `thermal_serious`, `thermal_critical`, `battery_too_hot` | Heat limits: 2 min at serious, critical at once, or the pack temperature limit |
| `stopped` | `roost off`, the menu, or a notification's **Stop** |
| `rebooted` | A new boot found an old session (the boot scrub) |
| `shutdown` | roostd received SIGTERM (shutdown or a service stop) |
| `logout` | The console user changed away from the owner |
| `external_flag_change` | Something outside roost cleared the flag mid-session |
| `flag_state_unknown` | The flag could not be read back |
| `failsafe_recovery` | The failsafe ended a session for a hung or dead roostd |
| `uninstall` | `roost uninstall` ended the session |

| `sleep` | Meaning |
| --- | --- |
| `confirmed` | Sleep was requested and the kernel announced it |
| `requested` | Sleep was requested but not yet confirmed (the row updates later) |
| `skipped_lid_open` | The lid was open, so normal sleep rules apply and nothing was forced |
| `skipped_lid_unknown` | The lid state was unknown (CI runners, VMs); roost never forces sleep then |
| `skipped_desk` | Desk (clamshell with display) mode was active |
| `skipped_policy` | The stop asked for no sleep (uninstall, shutdown) |
| `failed` | Every sleep request failed; the Mac stays awake with normal sleep rules |

To check what the Mac itself did, compare with `pmset -g log`:

```sh
pmset -g log | grep -E ' (Sleep|Wake|DarkWake) ' | tail -20
```

A healthy closed-lid session shows no `Sleep` row between the start and the end,
then `Entering Sleep state due to 'Software Sleep …'` within seconds of the end.

## Common symptoms

**A session ended early.** Run `roost log -n 1` and read the reason. Battery and
heat stops are deliberate: they replace the protections the flag disables.
`external_flag_change` means another tool or a manual `pmset` cleared the flag.

**SSH dropped during a session.** Roost keeps the Mac awake; it does not promise
the network stays up. Wi-Fi power saving, a roaming access point, or Tailscale
re-keying can drop a connection. Retry, then check
`ssh mac zsh -lc 'roost status --json'`: `active: true` means the session is still
running.

**`roost: command not found` over SSH.** Non-login SSH may omit `/usr/local/bin`.
Use `ssh mac zsh -lc '…'`.

**No banner appeared.** Run `roost doctor` and read the Notifications section.
Without permission, roostd posts a plain fallback banner that macOS attributes to
Script Editor.

**The menu-bar bird is missing.** Roost.app is not running. Doctor prints the
`launchctl kickstart -k gui/<uid>/com.bbugyi.roost` fix. The session itself does
not depend on the app.

**The drill failed.** The drill prints which step failed:

- *held awake with the lid closed*: the lid never closed, or the Mac slept before
  the timer. Check `pmset -g log` for a `Clamshell Sleep` row, and doctor's Sleep
  override section.
- *ended by the timer*: something else ended the session first; `roost log -n 1`
  says what.
- *sleep requested and confirmed*: the lid was open at the end, or the sleep
  request failed; see the `sleep` field above.
- *woke when the lid opened*: no wake was recorded; open the lid and wait a few
  seconds before answering.
- *the lock screen appeared*: set the screen lock to Immediately.

## Logs

roostd and Roost.app log to the unified log under one subsystem:

```sh
log show --last 1h --predicate 'subsystem == "com.bbugyi.roost"'
log stream --predicate 'subsystem == "com.bbugyi.roost"'
```

The `roostd` category covers the daemon and failsafe; `app` covers the menu-bar
app, banners, acknowledgements, and hooks.

## Removing Roost

```sh
sudo roost uninstall
```

Uninstall ends any session, verifies `SleepDisabled = No`, and only then removes
the failsafe job, the daemon, the app, the LaunchAgent, the policy, and the
runtime directories. If the flag cannot be verified clear, it stops before
removing the failsafe and prints `sudo pmset -a disablesleep 0`.

## See also

- [Safety](safety.md): why the flag is dangerous and the rules roost follows.
- [Configuration](configuration.md): floors, caps, heat limits, and hooks.
- [CLI reference](cli.md#doctor) for every doctor check and the drill steps.
- [Agents](agents.md) for the SSH contract.
