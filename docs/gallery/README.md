# Roost gallery

Rendered at 2× by `Roost --render-gallery` (`just gallery`). These snapshots
are the contract for the panel and status-item views; compare them with the
mockups in [`docs/design.md`](../design.md).

Gallery mode uses a solid popover-like background because materials do not
render offscreen. Live mode uses the real menu-bar popover material.

## App icon

![App icon](app-icon.png)

Twilight-indigo squircle, original bird silhouette perched on a closed-laptop
bar, amber pilot light (`#FFC777`). Drawn by `scripts/make-icon.swift`
(`just icon`). SF Symbols are not used in the app icon.

## Panel states

Each panel is 320 pt wide.

| State | Light | Dark |
| --- | --- | --- |
| Off — duration and floor chips, start | ![off light](panel-off-light.png) | ![off dark](panel-off-dark.png) |
| Custom entry — `45m` with live end preview | ![custom light](panel-custom-entry-light.png) | ![custom dark](panel-custom-entry-dark.png) |
| Below floor — start disabled, one-line reason | ![below light](panel-below-floor-light.png) | ![below dark](panel-below-floor-dark.png) |
| Not installed — selectable `sudo roost install` | ![not-installed light](panel-not-installed-light.png) | ![not-installed dark](panel-not-installed-dark.png) |
| On — countdown, progress, extend and stop | ![on light](panel-on-light.png) | ![on dark](panel-on-dark.png) |
| Ending soon — same layout, orange countdown | ![ending light](panel-ending-soon-light.png) | ![ending dark](panel-ending-soon-dark.png) |
| Problem — daemon unreachable | ![problem light](panel-problem-light.png) | ![problem dark](panel-problem-dark.png) |
| First run — card plus Allow notifications | ![first-run light](panel-first-run-light.png) | ![first-run dark](panel-first-run-dark.png) |

## Status-item states

Drawn on light and dark menu-bar strips. Off and on are template glyphs;
ending soon is system orange; problem adds a red exclamation badge.

| State | Light | Dark |
| --- | --- | --- |
| Off — `bird` | ![status off light](status-off-light.png) | ![status off dark](status-off-dark.png) |
| On — `bird.fill` + `1:42` | ![status on light](status-on-light.png) | ![status on dark](status-on-dark.png) |
| Ending soon — orange tint | ![status ending light](status-ending-soon-light.png) | ![status ending dark](status-ending-soon-dark.png) |
| Problem — red badge | ![status problem light](status-problem-light.png) | ![status problem dark](status-problem-dark.png) |