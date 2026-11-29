# Roost design languages

Calm, exact, quick to read. Adapted from `nut` so Bryan's tools feel like one family.

## Terminal design language (CLI)

- **Glyphs.** `● ○ ✓ ⚠ ✗ →`, with ASCII fallbacks `* - ok !! xx ->` for non-UTF-8
  locales, `TERM=dumb`, or `--ascii`.
- **Color.** Color carries meaning only: green for on, amber for ending soon, red for a
  problem, and dim for secondary text. `--color auto|always|never` is supported,
  `NO_COLOR` and `CLICOLOR_FORCE` are honored, and pipes never get ANSI.
- **Numbers read like speech.** Durations look like `1h 42m` or `42m`, end times like
  `4:32 PM` (local), and percentages like `61%`.
- **Voice.** Use short sentences. Every `✗`/`⚠` line is followed by `→ <exact command>`.
  No exclamation marks and no emoji.
- **Machine output.** `-j/--json` emits `{"schema_version": 1, …}`. Exit codes are 0 for
  success, 1 for an operational failure or refusal, and 2 for usage.

```text
$ roost
 ○ roost is off · closing the lid sleeps the Mac
   battery  82% · on battery · lid open · thermal nominal
   last     Tue 2:00–3:47 PM · battery reached 20% · slept
   → roost on            (defaults: 2h, stop at 20%)

$ roost on 90m --floor 30
 ● roost is on · awake with the lid closed
   until 4:32 PM (1h 30m) or 30% battery, whichever comes first
   battery  61% · on battery · lid open · thermal nominal
   → close the lid now · roost extend 30m · roost off

$ roost status
 ● roost is on · 1h 42m left · until 4:32 PM
   ████████████░░░░░░░░  started 2:50 PM from athena
   battery  61% · stops at 20% · ≈ 4:10 PM at this rate
   power    on battery · lid closed · thermal nominal
   ssh      athena (2), apollo

$ roost on
 ✗ battery is at 18%, at or below the 20% floor
   → plug in, or: roost on --floor 15

$ roost off                      # over SSH with the lid closed
 ● stopping · normal sleep is back
   the Mac sleeps in a few seconds; this SSH connection will drop
```

## GUI design language (Roost.app)

- **Status item.** Always present while the app runs, in both states.

  | State                                              | Look                                                          |
  | -------------------------------------------------- | ------------------------------------------------------------- |
  | Off                                                | `bird` template glyph, no text                                |
  | On                                                 | `bird.fill` + `1:42` (h:mm, monospaced digits)               |
  | Ending soon (≤ 10 min, ≤ floor + 5%, thermal fair) | same, tinted system orange                                    |
  | Problem (daemon unreachable > 10 s, flag mismatch) | `bird` with a red `exclamationmark` badge; the panel explains |
  - Shape and text carry the state; color only reinforces it.
  - The tooltip and VoiceOver label read "Roost: awake with the lid closed until 4:32 PM
    or 20% battery" or "Roost: off — closing the lid sleeps the Mac".
  - A brief `symbolEffect` bounce marks a state change, unless Reduce Motion is on.

- **Panel.** A popover 320 pt wide, using system materials and typography, light and
  dark.

  ```text
   Off                                        On
  ┌──────────────────────────────────┐       ┌──────────────────────────────────┐
  │ Roost                         ⋯  │       │ ● Awake with lid closed       ⋯  │
  │ Closing the lid sleeps the Mac.  │       │ 1:42:10                          │
  │                                  │       │ left · until 4:32 PM             │
  │ STAY AWAKE FOR                   │       │ ▰▰▰▰▰▰▰▰▰▰▰▰▱▱▱▱▱▱               │
  │ [30m] [1h] [●2h] [4h] [Custom…]  │       │ Battery  61% · stops at 20%      │
  │ STOP AT BATTERY                  │       │          ≈ 4:10 PM at this rate  │
  │ [10%] [●20%] [30%] [50%]         │       │ Power    On battery · Lid open   │
  │                                  │       │ Heat     Normal                  │
  │ ┌──────────────────────────────┐ │       │ SSH      athena, apollo          │
  │ │ Stay awake with lid closed   │ │       │                                  │
  │ └──────────────────────────────┘ │       │ [+30m] [+1h]       [Stop ▾]      │
  │ Ends 4:32 PM or at 20% battery,  │       │                                  │
  │ whichever comes first.           │       │ Last: Tue 2:00–3:47 PM ·         │
  │ Start, then close the lid.       │       │ battery reached 20% · slept      │
  └──────────────────────────────────┘       └──────────────────────────────────┘
  ```

  - **Defaults.** The pre-selected chips come from the config.
  - **Custom duration.** The field accepts `45m`, `2h30m`, or `until 18:00`, with a live
    "ends 6:00 PM" preview and inline validation.
  - **Blocked start.** At or below the floor on battery, the button is disabled with one
    sentence of explanation ("Battery is at 18% — plug in or pick a lower floor").
  - **Daemon unreachable.** The panel says so, with a copyable `sudo roost install`.
  - **Stop menu.** `Stop ▾` offers **Stop** (restore normal sleep) and **Stop & Sleep**
    (sleep now).
  - **`⋯` menu.** Recent sessions, Open config, About, and Quit. Quit is hidden while a
    session runs, so the icon cannot vanish mid-session.
  - **First-run card.** "Roost keeps this Mac awake with the lid closed, for a while.
    Pick how long, close the lid, and it goes to sleep on its own when time is up or the
    battery gets low. Keep it on a desk, not in a bag." It has an **Allow
    notifications** button and a **Not now** dismissal action.
  - **Keyboard.** Return starts, Esc closes, ⌘. stops.

- **Notifications.** `UNUserNotificationCenter` with roost's own icon. All copy lives in
  `RoostCore.Copy`, so CLI, app, and fallback wording match.
  - **On.** "Roost is on". "Awake with the lid closed until 4:32 PM or 20% battery.
    Started from athena." Actions: **+30 min**, **Stop**.
  - **Ending soon.** "Roost ends in 10 minutes". "At 4:32 PM the Mac goes back to normal
    sleep, and sleeps right away if the lid is closed." Or "Battery is at 25% · Roost
    stops at 20%". Actions: **+30 min**, **+1 hour**, **Stop**.
  - **Off.** "Roost is off". "{Reason}. Normal sleep is back." When the lid is closed it
    adds "Sleeping now." Reasons: time's up; battery reached 20%; the Mac got too hot;
    the battery got too hot; stopped from athena; stopped from the menu bar; the Mac
    restarted; recovered by the failsafe; the sleep setting was changed outside Roost;
    battery level couldn't be read; you logged out.
- **App icon.** Drawn in code (`scripts/make-icon.swift` → iconset → `iconutil`): a
  twilight-indigo squircle gradient, a bird silhouette perched on a closed-laptop
  "branch", and a small warm amber pilot light (`#FFC777`). SF Symbols are not allowed
  in app icons, so the icon is original art that echoes the `bird` glyph.
- **Accessibility.** Every control has a VoiceOver label that includes state and expiry.
  Countdowns use monospaced digits. Contrast holds in Increase Contrast mode.

The committed snapshots live in [`docs/gallery`](gallery/README.md), rendered at
2× by `Roost --render-gallery` (`just gallery`). Compare those PNGs with the
mockups above.

Deliberate deviations from the ASCII mockups:

- The panel header includes a small bird glyph. In live mode it bounces on presenter
  state changes because the status-item image cannot animate reliably in the menu bar.
- Gallery PNGs use a solid popover-like background. SwiftUI materials do not
  render offscreen; the live panel uses the real menu-bar popover material.
- Gallery mode draws the `⋯` control, Stop menu, and custom-duration field as
  static chrome. SwiftUI `Menu` and `TextField` render as missing-symbol
  placeholders offscreen; live mode uses the real controls.
- The first-run card sits above the off-state duration and floor chips, matching
  the presenter rather than a separate mockup.
- The card ends automatically once notifications are allowed and hides its button
  after a denial, because macOS does not ask twice.
- The on-state fixture has the lid closed, so the Power line reads
  "On battery · Lid closed".

Every UI phase snapshot-tests against this file.
