# roost

Keep a MacBook awake with its lid closed — on demand, bounded, and safe.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gallery/panel-on-dark.png">
    <img alt="The Roost menu-bar panel during a session: 1:42:10 left, until 4:32 PM, battery 61% stops at 20%, lid closed, SSH from athena and apollo, with +30 min, +1 hour, and Stop buttons" src="docs/gallery/panel-on-light.png" width="344">
  </picture>
</p>

A roost is where a bird settles, wings folded, still alive: the Mac with its lid
closed, still awake. Start a **session** from the menu bar or over SSH. The Mac
stays reachable with the lid shut until the time is up, the battery reaches your
floor, or it gets too hot. Then normal sleep comes back, and a closed Mac goes to
sleep right away. A bird in the menu bar and start and stop banners show at a
glance whether a session is on.

## What it is, and what it isn't

**It is** a bounded lease on one undocumented, root-only switch
(`SleepDisabled`, the `pmset -a disablesleep` flag), owned by a small root daemon
that always gives it back: on the timer, at the battery floor, on heat, on
logout, after a crash or hang (a 60-second failsafe job), and after a reboot (a
boot scrub).

**It isn't:**

- **A reachability guarantee.** Roost keeps the Mac awake. Wi-Fi, Tailscale, and
  `sshd` still have to cooperate, so treat SSH as best-effort.
- **A way to run GUI tests while locked.** The screen locks when the lid closes;
  roost only keeps the system awake.
- **For bags.** While the flag is set, macOS will not sleep even to save itself
  from low battery or heat. Roost's floor and thermal stop replace those
  protections, but a closed Mac in a bag still runs hot. Keep it on a desk.
- **An indefinite mode.** Every session ends. The longest is capped by a
  root-owned policy (8 hours by default).

## Quickstart

```sh
roost                      # is a session on?
roost on                   # 2 hours, stop at 20% battery (your defaults)
roost on 90m --floor 30    # or pick the length and the floor
roost extend 30m           # more time, never past the cap
roost off                  # end it now; a closed Mac sleeps in a few seconds
```

```text
$ roost on 90m --floor 30
 ● roost is on · awake with the lid closed
   until 4:32 PM (1h 30m) or 30% battery, whichever comes first
   battery  61% · on battery · lid open · thermal nominal
   → close the lid now · roost extend 30m · roost off
```

From the menu bar: click the bird, pick a length and a floor, and choose
**Stay awake with lid closed**. Then close the lid.

## For agents

Remote agents on other machines arm sessions over SSH. The CLI is the contract;
see [docs/agents.md](docs/agents.md).

```sh
ssh mac zsh -lc 'roost status --json'   # read active, session.remaining_seconds
ssh mac zsh -lc 'roost on 2h'           # arm (only when Bryan asked for it)
ssh mac zsh -lc 'roost off'             # stop when done, so the Mac sleeps early
ssh mac zsh -lc 'roost doctor --json'   # diagnose; read-only
```

Agents may run `status`, `on`, `extend`, `off`, `log`, `doctor`, and `config`.
They never run `roost drill` or `sudo`.

## Safety rules

1. Only `roostd` writes `SleepDisabled`, through fixed-argv `pmset` and an
   IORegistry read-back. Unit tests use fakes.
2. No turn ends with an owned flag set unless a roostd-enforced session is running
   and Bryan has been told.
3. Lid unknown means no forced sleep.
4. Privilege only through gates: never run raw `sudo`.
5. Physical tests are supervised, on a desk, never in a bag. Agents never run
   `roost drill`.
6. Agents may use the product over SSH (`status`, `on`, `extend`, `off`, `log`,
   `doctor`, `config`).

The full rules and the three traps of `SleepDisabled` are in
[docs/safety.md](docs/safety.md).

## Commands

| Command | What it does |
| --- | --- |
| `roost` / `roost status [-w]` | Show whether a session is on (`--watch` redraws as it changes) |
| `roost on [WHEN] [-f PCT]` | Start a session. `WHEN` is `90m`, `2h`, or `until 17:30` |
| `roost extend [DURATION]` | Add time (default `30m`), never past the cap |
| `roost off [--sleep]` | End the session; `--sleep` sleeps now even with the lid open |
| `roost log [-n N]` | Recent sessions, why each ended, and whether the Mac slept |
| `roost doctor` | Check the install, sleep override, reachability, notifications, security, and the last drill |
| `roost drill` | Guided closed-lid test, run at the Mac by a person |
| `roost config show\|path` | Effective settings and where each came from |
| `roost install` / `uninstall` | Plan-hashed install and removal (root) |
| `roost completion zsh\|bash\|fish` | Shell completions |
| `roost version` | Print the version |

`status`, `on`, `extend`, `off`, `log`, `doctor`, `install`, `uninstall`, and
`version` take `-j/--json`; output commands take `--ascii` and
`--color auto|always|never`. Exit codes: `0` success, `1` failure or refusal, `2`
usage. Details: [docs/cli.md](docs/cli.md).

## Install and uninstall

Roost needs macOS 14 or later and builds with the Swift 6 toolchain (Command Line
Tools are enough). It has no third-party dependencies apart from Apple's
`swift-argument-parser` for the CLI.

```sh
just bundle                                   # release build plus Roost.app
.build/release/roost install --dry-run        # review the plan and its hash
sudo .build/release/roost install --yes --expect-plan <hash> --from .build/release
roost doctor                                  # all green except Proof
roost drill                                   # at the Mac, lid open, on a desk
```

The installer owns every installed file: `/usr/local/bin/roost`, roostd and its
two LaunchDaemons, `/Applications/Roost.app` with its login agent, and the
root-owned policy. Re-running it with nothing to change prints
`✓ Already converged`. On the agent-managed Mac, installs go through a
`/sase_sudo` gate with `--expect-plan`; see [docs/agents.md](docs/agents.md).

```sh
sudo roost uninstall
```

Uninstall ends any session, verifies the flag is clear, and only then removes the
failsafe, the daemon, the app, and the policy.

## Documentation

- [Configuration and hooks](docs/configuration.md): `~/.config/roost/config.toml`,
  the root-enforced policy, and `on_start` / `on_warn` / `on_stop` hooks with a
  phone-notification example.
- [Troubleshooting](docs/troubleshooting.md): manual recovery with
  `sudo pmset -a disablesleep 0`, and how to read `roost doctor` and `roost log`.
- [CLI reference](docs/cli.md) and [agent contract](docs/agents.md).
- [Safety](docs/safety.md), [architecture](docs/architecture.md), and
  [design languages](docs/design.md) with the [gallery](docs/gallery/README.md).
- [Development](docs/development.md): the `just check` gate, Mac builds, signing,
  and the e2e job.
- Public background: the [Roost collection in the research index](https://github.com/bbugyi200/dev--research/blob/main/202612/public_repositories.md#bbugyi200roost), [bounded closed-lid sessions](https://github.com/bbugyi200/dev--research/blob/main/202611/mac_closed_lid_awake_sessions/mac_closed_lid_awake_sessions.md), and the [v0.1.0 supervised follow-through matrix](https://github.com/bbugyi200/dev--research/blob/main/202612/roost_v0_1_0_supervised_followthrough.md), a historical test design rather than evidence of a release pass.
- [Changelog](CHANGELOG.md).

## License

MIT. See [LICENSE](LICENSE).
