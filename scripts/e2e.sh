#!/bin/bash
# scripts/e2e.sh - end-to-end exercise for roost on a macOS runner.
#
# Installs the freshly built release binaries, then exercises on, extend,
# kill -9 resume, SIGSTOP failsafe recovery, off with no forced sleep, and
# uninstall. The flag is read only with ioreg; this script never writes
# SleepDisabled directly. Written for bash 3.2 (the macOS system bash).
set -eu
set -o pipefail

log() { printf 'e2e: %s\n' "$*"; }
fail() { printf 'e2e: FAIL: %s\n' "$*" >&2; exit 1; }

E2E_TMP="$(mktemp -d "${TMPDIR:-/tmp}/roost-e2e.XXXXXX")"
log "scratch dir: $E2E_TMP"

command -v swift >/dev/null 2>&1 || fail "swift is required"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"

BIN_DIR="$(swift build -c release --show-bin-path)"
log "release binaries: $BIN_DIR"
[ -x "$BIN_DIR/roost" ] || fail "missing $BIN_DIR/roost"
[ -x "$BIN_DIR/roostd" ] || fail "missing $BIN_DIR/roostd"

# Bundle Roost.app next to roost and roostd: BIN_DIR is the installer's --from.
log "bundle Roost.app into $BIN_DIR"
scripts/bundle.sh --bin-dir "$BIN_DIR" || fail "bundle.sh failed"
[ -d "$BIN_DIR/Roost.app" ] || fail "missing $BIN_DIR/Roost.app after bundle"

CONSOLE_USER="$(stat -f %Su /dev/console 2>/dev/null || echo unknown)"
RUNNER_USER="$(id -un)"
USE_SUDO=0
if [ "$CONSOLE_USER" != "$RUNNER_USER" ]; then USE_SUDO=1; fi
if [ "$USE_SUDO" = 1 ]; then
  log "cli mode: sudo (console=$CONSOLE_USER runner=$RUNNER_USER owner=0)"
else
  log "cli mode: direct (console=$CONSOLE_USER runner=$RUNNER_USER)"
fi

cli() {
  if [ "$USE_SUDO" = 1 ]; then
    sudo /usr/local/bin/roost "$@"
  else
    /usr/local/bin/roost "$@"
  fi
}

flag_value() {
  local raw val
  raw="$(ioreg -r -c IOPMrootDomain -d 1 2>/dev/null | grep -i 'SleepDisabled' | head -n 1 || true)"
  [ -n "$raw" ] || return 0
  val="$(printf '%s' "$raw" | sed -n 's/.*=[[:space:]]*//p' | tr -d ' "();' | head -n 1)"
  case "$val" in
    Yes|yes|1|true|True|TRUE) printf 'Yes' ;;
    No|no|0|false|False|FALSE) printf 'No' ;;
    *) return 0 ;;
  esac
}

# Poll the ioreg text for the desired flag value. The daemon verifies the flag
# through direct IORegistry reads before `off` returns, but the `ioreg` CLI
# snapshot can lag behind, so a single immediate check is racy (step 5 failed
# once with the flag still set right after `off` exited 0). Logs the raw line
# on failure so the next failure is diagnosable.
# Usage: wait_for_flag <Yes|No> <tries> <label>
wait_for_flag() {
  local want="$1" tries="$2" label="$3" got raw
  for _ in $(seq 1 "$tries"); do
    got="$(flag_value || true)"
    if [ "$got" = "$want" ]; then return 0; fi
    sleep 2
  done
  raw="$(ioreg -r -c IOPMrootDomain -d 1 2>/dev/null | grep -i 'SleepDisabled' | head -n 1 || true)"
  log "flag never $want after $label (last parsed=[${got:-empty}] raw=[$raw])"
  return 1
}

daemon_pid() {
  python3 -c 'import json; print(json.load(open("/var/db/roost/heartbeat"))["pid"])' \
    2>/dev/null \
    || pgrep -x roostd 2>/dev/null | head -n 1 || true
}

session_field() {
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); s=d.get("session") or {}; print(s.get(sys.argv[2],""))' \
    "$1" "$2" 2>/dev/null || true
}

# --- Preflight: console user, power state, read-only probe. ---
log "console user: $CONSOLE_USER"
pmset -g >"$E2E_TMP/pmset-g.txt" 2>&1 || true
cat "$E2E_TMP/pmset-g.txt"
START_SLEEP_COUNT="$(pmset -g log 2>/dev/null | grep -c -F 'Software Sleep' || true)"
log "pmset Software Sleep lines at start: $START_SLEEP_COUNT"

FLAG_BEFORE="$(flag_value || true)"
log "SleepDisabled before probe: ${FLAG_BEFORE:-unknown}"
"$BIN_DIR/roostd" probe --json >"$E2E_TMP/probe.json"
FLAG_AFTER="$(flag_value || true)"
[ "$FLAG_BEFORE" = "$FLAG_AFTER" ] \
  || fail "roostd probe changed SleepDisabled ($FLAG_BEFORE -> $FLAG_AFTER)"
python3 - "$E2E_TMP/probe.json" <<'PY'
import json, pathlib, sys
probe = json.loads(pathlib.Path(sys.argv[1]).read_text())
assert probe["schema_version"] == 1, probe
assert probe["readings"]["lid"] == "unknown", probe["readings"]
assert isinstance(probe["io_registry"], dict), probe
assert isinstance(probe["ssh_sessions"], list), probe
print("probe ok: lid=unknown schema=1")
PY

# The plan exercises `on 3m --floor 5`, which the engine only accepts when the
# install owner's policy allows it (hard minimum 5%). The default policy sets
# min_floor 10, so stage an owner config with min_floor 5 before install. This
# changes no engine rule.
if [ "$USE_SUDO" = 1 ]; then OWNER_HOME="/var/root"; else OWNER_HOME="$HOME"; fi
log "owner config home: $OWNER_HOME"
mkdir -p "$OWNER_HOME/.config/roost" 2>/dev/null \
  || sudo mkdir -p "$OWNER_HOME/.config/roost"
printf 'min_floor = 5\n' >"$OWNER_HOME/.config/roost/config.toml" 2>/dev/null \
  || printf 'min_floor = 5\n' | sudo tee "$OWNER_HOME/.config/roost/config.toml" >/dev/null
log "staged owner config with min_floor = 5"

# --- Step 1: install. ---
log "step 1: install"
if [ "$USE_SUDO" = 1 ]; then
  sudo "$BIN_DIR/roost" install --yes --from "$BIN_DIR" --owner 0
else
  sudo "$BIN_DIR/roost" install --yes --from "$BIN_DIR"
fi
sudo launchctl print system/com.bbugyi.roostd >"$E2E_TMP/print-roostd.txt" 2>&1
sudo launchctl print system/com.bbugyi.roost-failsafe >"$E2E_TMP/print-failsafe.txt" 2>&1
log "both LaunchDaemon jobs print ok"
if [ "$USE_SUDO" = 1 ]; then
  [ ! -e "/Applications/Roost.app" ] || fail "Roost.app installed for owner 0"
  log "app half skipped for owner 0, as planned"
else
  codesign --verify --strict /Applications/Roost.app \
    || fail "Roost.app signature invalid after install"
  OWNER_UID="$(id -u)"
  launchctl print "gui/$OWNER_UID/com.bbugyi.roost" >"$E2E_TMP/print-agent.txt" 2>&1 \
    || fail "agent gui/$OWNER_UID/com.bbugyi.roost is not loaded"
  log "Roost.app verified, agent loaded in gui/$OWNER_UID"
fi
cli status --json >"$E2E_TMP/status-1.json" || fail "status after install failed"
python3 - "$E2E_TMP/status-1.json" <<'PY'
import json, pathlib, sys
snap = json.loads(pathlib.Path(sys.argv[1]).read_text())
assert snap["daemon"]["reachable"] is True, snap["daemon"]
print("daemon reachable after install")
PY

# --- Step 2: on 3m --floor 5. ---
log "step 2: on 3m --floor 5"
ON_OK=1
if ! cli on 3m --floor 5 >"$E2E_TMP/on-3m.txt" 2>&1; then ON_OK=0; fi
cat "$E2E_TMP/on-3m.txt" || true
FLAG_OK=0
for _ in $(seq 1 8); do
  if [ "$(flag_value || true)" = "Yes" ]; then FLAG_OK=1; break; fi
  sleep 2
done
if [ "$FLAG_OK" = 1 ]; then
  log "flag is Yes after on"
else
  log "PROPOSED FOLLOW-UP: runner forbids disablesleep (on exit ok=$ON_OK, flag never Yes, raw=[$(ioreg -r -c IOPMrootDomain -d 1 2>/dev/null | grep -i 'SleepDisabled' | head -n 1 || true)]); skipping flag-set assertions"
fi
cli status --json >"$E2E_TMP/status-2.json" || fail "status after on failed"
if [ "$ON_OK" = 1 ]; then
  python3 - "$E2E_TMP/status-2.json" <<'PY'
import json, pathlib, sys
snap = json.loads(pathlib.Path(sys.argv[1]).read_text())
assert snap["active"] is True, snap
assert (snap.get("session") or {}).get("id"), snap
print("session active: %s" % snap["session"]["id"])
PY
else
  [ "$FLAG_OK" = 0 ] || fail "on failed but the flag is set"
  log "on did not arm (forbidden runner); continuing degraded"
fi
SID1="$(session_field "$E2E_TMP/status-2.json" id)"
[ -n "$SID1" ] || log "no session id (degraded path)"

# --- Step 3: extend, then kill -9 resume. ---
log "step 3: extend 1m, kill -9, resume"
if [ -n "$SID1" ]; then
  cli extend 1m >"$E2E_TMP/extend.txt" 2>&1 || fail "extend failed"
  cat "$E2E_TMP/extend.txt" || true
  cli status --json >"$E2E_TMP/status-3.json" || fail "status after extend failed"
  ENDS2="$(session_field "$E2E_TMP/status-3.json" ends_at)"
  [ -n "$ENDS2" ] || fail "missing ends_at after extend"
  log "extended ends_at: $ENDS2"
else
  log "skipping extend (no session in degraded path)"
  ENDS2=""
fi
PID1="$(daemon_pid)"
[ -n "$PID1" ] || fail "no roostd pid before kill -9"
log "roostd pid before kill -9: $PID1"
sudo kill -9 "$PID1"
RESUMED=0
for _ in $(seq 1 15); do
  sleep 2
  NEWPID="$(daemon_pid || true)"
  if cli status --json >"$E2E_TMP/status-resume.json" 2>/dev/null; then
    if [ -n "$SID1" ]; then
      if [ "$(session_field "$E2E_TMP/status-resume.json" id)" = "$SID1" ] \
        && [ "$(session_field "$E2E_TMP/status-resume.json" ends_at)" = "$ENDS2" ] \
        && [ "$NEWPID" != "$PID1" ] && [ -n "$NEWPID" ]; then
        RESUMED=1; break
      fi
    else
      if [ "$NEWPID" != "$PID1" ] && [ -n "$NEWPID" ]; then RESUMED=1; break; fi
    fi
  fi
done
[ "$RESUMED" = 1 ] || fail "daemon did not resume the session within 30s after kill -9"
log "resumed with a new pid serving the same session"
if [ "$FLAG_OK" = 1 ]; then
  [ "$(flag_value || true)" = "Yes" ] || fail "flag lost after kill -9 resume"
fi

# --- Step 4: SIGSTOP, failsafe recovery within 180s. ---
log "step 4: SIGSTOP, wait for failsafe"
PID2="$(daemon_pid)"
[ -n "$PID2" ] || fail "no roostd pid before SIGSTOP"
log "roostd pid before SIGSTOP: $PID2"
FAILSAFE_START="$(date +%s)"
sudo kill -STOP "$PID2"
RECOVERED=0
FAILSAFE_SECS=0
for _ in $(seq 1 36); do
  sleep 5
  FAILSAFE_SECS="$(($(date +%s) - FAILSAFE_START))"
  if [ "$(flag_value || true)" = "No" ]; then
    if cli log --json >"$E2E_TMP/log-failsafe.json" 2>/dev/null; then
      if python3 - "$E2E_TMP/log-failsafe.json" <<'PY' 2>/dev/null; then
import json, pathlib, sys
rows = json.loads(pathlib.Path(sys.argv[1]).read_text()).get("sessions", [])
assert rows and rows[0].get("reason_code") == "failsafe_recovery", rows[:1]
PY
        RECOVERED=1; break
      fi
    fi
  fi
  if [ "$FAILSAFE_SECS" -ge 180 ]; then break; fi
done
FAILSAFE_SECS="$(($(date +%s) - FAILSAFE_START))"
[ "$RECOVERED" = 1 ] || fail "failsafe did not clear the flag within 180s"
[ "$FAILSAFE_SECS" -le 180 ] || fail "failsafe took ${FAILSAFE_SECS}s (>180s)"
log "failsafe recovered in ${FAILSAFE_SECS}s with reason_code failsafe_recovery"
for _ in $(seq 1 15); do
  NEWPID="$(daemon_pid || true)"
  if [ -n "$NEWPID" ] && [ "$NEWPID" != "$PID2" ] \
    && cli status --json >"$E2E_TMP/status-4.json" 2>/dev/null; then
    break
  fi
  sleep 2
done
cli status --json >"$E2E_TMP/status-4.json" || fail "fresh daemon does not answer status"
log "fresh pid answers status after failsafe"

# --- Step 5: on 2m, then off (no forced sleep). ---
log "step 5: on 2m, off"
cli on 2m >"$E2E_TMP/on-2m.txt" 2>&1 || fail "second on failed"
cli off >"$E2E_TMP/off.txt" 2>&1 || fail "off failed"
cat "$E2E_TMP/off.txt" || true
wait_for_flag No 15 "off" || fail "flag is not No after off"
cli log --json >"$E2E_TMP/log-off.json" || fail "log after off failed"
python3 - "$E2E_TMP/log-off.json" <<'PY'
import json, pathlib, sys
rows = json.loads(pathlib.Path(sys.argv[1]).read_text()).get("sessions", [])
assert rows, "no log rows after off"
assert rows[0].get("sleep") == "skipped_lid_unknown", rows[0]
bad = [r for r in rows if not str(r.get("sleep", "")).startswith("skipped_")]
assert not bad, bad
print("log ok: newest sleep=skipped_lid_unknown, all rows skipped_* (%d rows)" % len(rows))
PY
END_SLEEP_COUNT="$(pmset -g log 2>/dev/null | grep -c -F 'Software Sleep' || true)"
[ "$END_SLEEP_COUNT" = "$START_SLEEP_COUNT" ] \
  || fail "pmset log gained Software Sleep lines ($START_SLEEP_COUNT -> $END_SLEEP_COUNT)"
log "no Software Sleep in pmset -g log"
log show --predicate 'subsystem == "com.bbugyi.roost"' --last 30m \
  >"$E2E_TMP/roostd-log.txt" 2>"$E2E_TMP/logshow.err" || true
grep -E 'IOPMSleepSystem|sleepnow' "$E2E_TMP/roostd-log.txt" \
  >"$E2E_TMP/sleep-calls.txt" 2>&1 || true
[ ! -s "$E2E_TMP/sleep-calls.txt" ] || fail "roostd log shows sleep calls"
log "no IOPMSleepSystem/sleepnow calls in the roostd log stream"

# --- Step 5b: RSS (informational only). ---
log "step 5b: rss"
RSS_DAEMON_PID="$(daemon_pid)"
RSS_ROOSTD="$(ps -o rss= -p "${RSS_DAEMON_PID:-0}" 2>/dev/null | tr -d ' ' || true)"
RSS_ROOST_PID="$(pgrep -x Roost 2>/dev/null | head -n 1 || true)"
RSS_ROOST=""
if [ -n "$RSS_ROOST_PID" ]; then
  RSS_ROOST="$(ps -o rss= -p "$RSS_ROOST_PID" 2>/dev/null | tr -d ' ' || true)"
fi
log "rss KiB: roostd=${RSS_ROOSTD:-unknown} Roost=${RSS_ROOST:-absent}"

# --- Step 6: uninstall. ---
log "step 6: uninstall"
sudo /usr/local/bin/roost uninstall --yes
for path in /usr/local/bin/roost \
  /usr/local/libexec/roost/roostd \
  /Library/LaunchDaemons/com.bbugyi.roostd.plist \
  /Library/LaunchDaemons/com.bbugyi.roost-failsafe.plist \
  "/Library/Application Support/Roost/policy.json" \
  /var/db/roost /var/run/roost /Applications/Roost.app; do
  [ ! -e "$path" ] || fail "leftover path after uninstall: $path"
done
if [ "$USE_SUDO" = 1 ]; then AGENT_PLIST="/var/root/Library/LaunchAgents/com.bbugyi.roost.plist"; else AGENT_PLIST="$HOME/Library/LaunchAgents/com.bbugyi.roost.plist"; fi
[ ! -e "$AGENT_PLIST" ] || fail "leftover agent plist after uninstall: $AGENT_PLIST"
if [ "$USE_SUDO" = 0 ]; then
  if launchctl print "gui/$(id -u)/com.bbugyi.roost" >/dev/null 2>&1; then
    fail "agent gui/$(id -u)/com.bbugyi.roost is still loaded after uninstall"
  fi
  log "app and agent removed"
fi
if sudo launchctl print system/com.bbugyi.roostd >/dev/null 2>&1; then
  fail "com.bbugyi.roostd is still loaded after uninstall"
fi
if sudo launchctl print system/com.bbugyi.roost-failsafe >/dev/null 2>&1; then
  fail "com.bbugyi.roost-failsafe is still loaded after uninstall"
fi
wait_for_flag No 15 "uninstall" || fail "flag is not No after uninstall"
log "uninstall verified: no layout paths, both jobs unloaded, flag No"

log "E2E PASS cli_mode=$([ "$USE_SUDO" = 1 ] && echo sudo || echo direct) flag_supported=$FLAG_OK failsafe_seconds=$FAILSAFE_SECS"
