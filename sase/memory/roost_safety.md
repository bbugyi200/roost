---
type: core
parent: AGENTS.md
description: Non-negotiable safety rules for roost closed-lid sessions.
---

# roost safety

1. Only `roostd` writes `SleepDisabled` (fixed-argv `pmset` + IORegistry read-back); tests use fakes.
2. Never end a turn with the flag set unless a `roostd`-enforced session runs and Bryan was told.
3. Lid unknown means no forced sleep.
4. Never run raw `sudo`; Mac root steps go through `/sase_sudo`.
5. Physical lid-closed tests are supervised, on a desk, never in a bag. Agents never run `roost drill`.
6. Agents may use the product over SSH: `status`, `on`, `extend`, `off`, `log`, `doctor`, `config`.
