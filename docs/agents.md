# roost for agents

Remote agents on athena or apollo arm bounded closed-lid sessions on the Mac
over SSH. The CLI is the contract. Never write `SleepDisabled` yourself.

## Check the window

```sh
ssh mac zsh -lc 'roost status --json'
```

Read `active` and `session.remaining_seconds`. If `daemon.reachable` is
`false`, roost is not installed or `roostd` is down; do not arm. Treat SSH
itself as best-effort: an "on" snapshot does not guarantee the next
connection will succeed.

Non-login SSH on the Mac may omit `/usr/local/bin`. Prefer `zsh -lc` so the
login PATH is used.

## Arm

Arm only with the lid open, or over an already-live SSH session. Closing the
lid on a running session is the point of the product; starting a session
while the lid is already closed from a host that is not already connected
leaves you no way in if something fails.

```sh
ssh mac zsh -lc 'roost on 2h --floor 20'
```

Defaults come from `~/.config/roost/config.toml` (`2h`, stop at `20%`). Flags
override the file. A start at or below the floor on battery is refused with
exit `1` and a `→` hint.

`SSH_CONNECTION` makes the origin `ssh{ip}` so the Mac can show "Started from
athena".

## Extend and stop

```sh
ssh mac zsh -lc 'roost extend 30m'
ssh mac zsh -lc 'roost off'
```

`extend` will not pass `started_at + max_duration`. `off` returns as soon as
the daemon accepts. If the lid is closed, the CLI warns that this SSH
connection will drop, and the Mac then sleeps.

Stop when the work is done so the Mac sleeps early instead of waiting out the
lease.

## Never

- Never run `roost drill`. It needs a TTY and a typed confirmation.
- Never run `sudo`. Install and other root steps go through a `/sase_sudo`
  gate with `--expect-plan`.
- Never arm an indefinite session. There is no such mode.

`roost log --json`, `roost config show`, and `roost doctor --json` are safe and
read-only.

## Diagnose

```sh
ssh mac zsh -lc 'roost doctor --json'
```

`ok` is `false` when any check failed; each non-`ok` check carries a `fix`
command or setting. A doctor `✗` on `sleep.flag` (a foreign flag or a failed
clear) means the Mac will not sleep with its lid closed: tell Bryan and follow
[troubleshooting](troubleshooting.md). Never run its `sudo` fixes yourself; route
them through `/sase_sudo`.

## Install

Get the plan hash without root, then submit the printed `sudo_argv` through
`/sase_sudo`. Never run the installer any other way.

```sh
ssh mac zsh -lc 'roost install --dry-run --json'
```

The JSON object has `plan_hash`, `owner_uid`, `policy`, `changes`, and
`sudo_argv`. That argv already includes `--yes --expect-plan <hash> --from
<dir> --owner <uid>`. Uninstall is the same flow:

```sh
ssh mac zsh -lc 'roost uninstall --dry-run --json'
```

Install refuses while a session is active. Uninstall ends the session first
and will not remove the failsafe job unless the sleep flag is verified clear.
Install also refuses when `--from` has no `Roost.app` (`→ just bundle`), and
uninstall removes `/Applications/Roost.app` plus the owner's LaunchAgent after
booting the agent out. A root owner skips the app half; uninstall without
`--owner` reuses the installed policy's owner.
