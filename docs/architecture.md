# Roost architecture

## Ownership

```mermaid
flowchart TB
    subgraph user["User session (bbugyi)"]
        app["Roost.app\nmenu bar, notifications, hooks"]
        cli["roost CLI\nlocal or SSH"]
    end
    subgraph root["Root (launchd)"]
        daemon["roostd run\nsole writer · lease · sensors · end txn"]
        failsafe["roostd failsafe\n60 s, RunAtLoad"]
    end
    subgraph macos["macOS"]
        flag["SleepDisabled\n(pmset flag)"]
        sleep["IOPMSleepSystem"]
        sensors["battery · lid · heat"]
    end
    app <-->|"socket events"| daemon
    cli -->|"socket requests"| daemon
    daemon ==> flag
    daemon ==> sleep
    failsafe -.-> sensors
    failsafe -.-> daemon
```

One owner per file: the installer owns every installed file (binaries, app,
LaunchDaemons, LaunchAgent). chezmoi owns only preferences and the tmux segment.
`roostd` (root) is the only writer of `SleepDisabled`. The menu-bar app and the CLI
are stateless clients. A failsafe job and a boot scrub restore normal sleep if the
daemon dies, hangs, or the Mac restarts.

## End transaction

These steps are idempotent under `/var/db/roost/lock`; the daemon and failsafe share
them:

1. Persist `ending` with its reason.
2. Emit `ending` to subscribers and wait for an app ack (≤ 3 s, or ≤ 8 s once hooks
   exist; 1 s for critical-thermal or failsafe ends, which skip hooks).
3. With no ack, post the `osascript` fallback via `launchctl asuser`.
4. Wait about 1 s more so the banner lands before sleep.
5. Run `pmset -a disablesleep 0` and verify `SleepDisabled = No` in the IORegistry.
   Poll for up to 2 s, retrying 3 times.
6. Call `IOPMSleepSystem` only if the lid is closed, desk mode is not active, and the
   stop allows sleep. Watch for the will-sleep message and retry at 5, 15, and 30 s.
7. Record the outcome (`sleep requested`, `sleep confirmed`, and the wake time on the
   next wake).
8. Delete the record.

If the clear fails, keep the record, show the red problem state, and keep retrying.
The failsafe keeps trying too.

## Machine layout (written only by `roost install`)

| Path                                                     | Owner / mode   | Purpose                                                      |
| -------------------------------------------------------- | -------------- | ------------------------------------------------------------ |
| `/usr/local/bin/roost`                                   | root:wheel 755 | CLI (root-owned, so `sudo`'s `secure_path` finds it)         |
| `/usr/local/libexec/roost/roostd`                        | root:wheel 755 | daemon and failsafe binary                                   |
| `/Applications/Roost.app`                                | root:wheel 755 | menu-bar app (`app` phase)                                   |
| `/Library/LaunchDaemons/com.bbugyi.roostd.plist`         | root:wheel 644 | `roostd run`, `KeepAlive`, `RunAtLoad`                       |
| `/Library/LaunchDaemons/com.bbugyi.roost-failsafe.plist` | root:wheel 644 | `roostd failsafe`, `StartInterval 60`, `RunAtLoad`           |
| `~bbugyi/Library/LaunchAgents/com.bbugyi.roost.plist`    | owner 644      | app at login, `KeepAlive {SuccessfulExit: false}`, Aqua only  |
| `/Library/Application Support/Roost/policy.json`         | root:wheel 644 | root-enforced `max_duration`, `min_floor`, `owner_uid`       |
| `/var/db/roost/{session.json,heartbeat,log.jsonl,lock}`   | root 644/600   | lease record, liveness, session history, mutation lock       |
| `/var/run/roost/{roostd.sock,status}`                    | root           | socket (peer-checked) and the one-line status for tmux       |
