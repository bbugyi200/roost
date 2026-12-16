# Roost safety

No supported macOS setting keeps a lid-closed MacBook awake on battery. The only lever
is the undocumented, root-only `SleepDisabled` flag (`pmset -a disablesleep 1`).
It has three traps, and the design exists to neutralize them:

The [bounded-session study](https://github.com/bbugyi200/dev--research/blob/main/202611/mac_closed_lid_awake_sessions/mac_closed_lid_awake_sessions.md) explains why clearing the override and observing sleep are separate checks.

1. **Global kill switch.** While the flag is set, the kernel refuses _every_ sleep,
   including its own low-battery and overheating emergency sleeps. Roost's floor and
   thermal stop **replace** those protections.
2. **Persistent.** `powerd` re-applies the flag at every boot. A boot scrub is mandatory.
3. **Clearing does not sleep a closed Mac.** The kernel only consults the flag on the
   lid-close transition. Every end path must clear the flag, verify it, and then call
   `IOPMSleepSystem` explicitly when the lid is shut. The hardware spike found no usable
   desk-mode signal: `deskMode` is `nil`. Automatic sleep therefore treats `nil` as not
   positively identified desk mode and sleeps when the lid is closed. Open or unknown
   lid state still never triggers forced sleep. This avoids stranding a closed Mac awake
   indefinitely awake when desk mode cannot be detected.

## Safety rules (non-negotiable in every phase)

1. **Sole writer.** Only `roostd` writes `SleepDisabled`, through the fixed argv
   `/usr/bin/pmset -a disablesleep 1|0` and an IORegistry read-back. The one exception
   is the `spike` phase's supervised sudo gates. No script, recipe, or test touches the
   real flag. Unit tests use fakes.
2. **No turn ends with an owned flag set** unless a real session is running with roostd
   enforcing its deadline and Bryan has been told. If a privileged step fails while the
   flag is set, stop. Ask Bryan (via `/sase_questions`) to run
   `sudo pmset -a disablesleep 0` at the Mac, then verify it.
3. **Lid unknown means no forced sleep.** CI runners and VMs have no clamshell and must
   never be asked to sleep. The e2e job asserts this.
4. **Privilege only through gates.** Never run raw `sudo`. Every root step on the Mac
   goes through one `/sase_sudo` request with `"machine": "mac"`, an exact argv, and
   `--expect-plan <hash>` for installs.
5. **Physical tests are supervised.** Any lid-closed test is announced to Bryan through
   `/sase_questions` with exact instructions. The Mac must be on a desk and ventilated,
   never in a bag. Agents never run `roost drill`, which needs a TTY and a typed
   confirmation.
6. **Agents may use the product.** Over SSH, agents may run `roost status`, `on`,
   `extend`, `off`, `log`, `doctor`, and `config`. Remote agents arming sessions is the
   product's purpose. Outside a supervised test they arm only when Bryan asked for it.

**Exit invariant:** `SleepDisabled = No`, verified in the IORegistry.
