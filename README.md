# roost

Keep a MacBook awake with its lid closed — on demand, bounded, and safe.

Roost is an on-demand, off-by-default mode that keeps the Mac awake with its lid
closed for a custom or default duration and battery floor. When either limit is
reached, the mode ends and the Mac sleeps the way it normally does when the lid
closes. A persistent menu-bar icon and start/stop notifications show at a glance
whether a session is on.

> Under construction: the portable session engine, v1 socket protocol, CLI,
> installer, and scripted fake daemon are in place. The macOS daemon, menu-bar
> app, and product polish phases are still in progress.

See `docs/cli.md` for commands and `docs/agents.md` for the remote-agent contract.

## Safety rules

1. Only `roostd` writes `SleepDisabled`, through fixed-argv `pmset` and an
   IORegistry read-back. Unit tests use fakes.
2. No turn ends with an owned flag set unless a roostd-enforced session is running
   and Bryan has been told.
3. Lid unknown means no forced sleep.
4. Privilege only through gates: never run raw `sudo`.
5. Physical tests are supervised, on a desk, never in a bag.
6. Agents may use the product over SSH (`status`, `on`, `extend`, `off`, `log`,
   `doctor`, `config`).

See `docs/safety.md` for the full rules and `docs/design.md` for the design
languages.
