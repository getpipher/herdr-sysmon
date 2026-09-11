#!/usr/bin/env bash
# poll.sh — Herdr Sysmon poller.
#
# Modes:
#   --spawn  detach a long-running poller and exit (used by the plugin startup hook)
#   --run    run the poll loop in the foreground (also the detached child mode)
#   --stop   kill a running poller and clear the pidfile
#
# The poller collects system metrics every SYSMON_CADENCE_SEC seconds and pushes
# them as custom workspace tokens via `herdr workspace report-metadata`. The
# sidebar config (config/sidebar.toml.snippet) renders them as $sys_* tokens.
#
# Reliability guarantees:
#   - no `set -e`: a single metric or herdr CLI failure never exits the loop
#   - every token is primed on the first cycle and never pushed empty
#   - per-workspace push; new workspaces picked up on the next cycle (<= cadence)
#   - pidfile guard prevents duplicate daemons across Herdr restarts

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SYSMON_ROOT="$PLUGIN_ROOT"

STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-$PLUGIN_ROOT/.state}"
mkdir -p "$STATE_DIR"
PIDFILE="$STATE_DIR/sysmon.pid"
LOGFILE="$STATE_DIR/sysmon.log"

HERDR="${HERDR_BIN_PATH:-herdr}"
CADENCE_SEC="${SYSMON_CADENCE_SEC:-5}"
SOURCE_ID="sysmon"

# shellcheck source=metrics.sh
source "$SCRIPT_DIR/metrics.sh"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*" >>"$LOGFILE"; }

# Enumerate workspace ids. Defensive against the exact `workspace list` JSON
# shape (not fully documented); tries the two likely locations and tolerates
# a missing field by yielding nothing rather than a jq error.
# NOTE: herdr CLI emits JSON by default; there is no --json flag.
list_workspace_ids() {
  "$HERDR" workspace list 2>/dev/null | jq -r '
    # herdr >= 0.8: workspaces carry no workspace_id; the id is the workspace
    # half of active_tab_id ("w3:t1" -> "w3").
    (.result.workspaces // .workspaces // [])
    | .[] | (.active_tab_id // "" | split(":")[0]) // .label // empty
  ' 2>/dev/null
}

# Collect every metric once, then push the full token set to every workspace.
push_all() {
  local cpu mem batt net disk time date path zoom prefix gpu
  cpu=$(sys_cpu); mem=$(sys_mem); batt=$(sys_batt); net=$(sys_net)
  disk=$(sys_disk); time=$(sys_time); date=$(sys_date); path=$(sys_path)
  zoom=$(sys_zoom); prefix=$(sys_prefix); gpu=$(sys_gpu)

  # Never-empty guards. The collectors already fall back, but a total command
  # failure (e.g. disk full, binary missing) can still yield an empty string;
  # coerce to a placeholder so the sidebar row never vanishes.
  [[ -z "$cpu" ]]   && cpu="--"
  [[ -z "$mem" ]]   && mem="--"
  [[ -z "$batt" ]]  && batt="--"
  [[ -z "$net" ]]   && net="--"
  [[ -z "$disk" ]]  && disk="--"
  [[ -z "$time" ]]  && time="--"
  [[ -z "$date" ]]  && date="--"
  [[ -z "$path" ]]  && path="--"
  [[ -z "$gpu" ]]   && gpu="--"

  local wids wid
  wids=$(list_workspace_ids)
  if [[ -z "$wids" ]]; then
    log "no workspaces found; retrying next cycle"
    return
  fi

  for wid in $wids; do
    "$HERDR" workspace report-metadata "$wid" --source "$SOURCE_ID" \
      --token "sys_gpu=$gpu" \
      --token "sys_cpu=$cpu" \
      --token "sys_mem=$mem" \
      --token "sys_batt=$batt" \
      --token "sys_net=$net" \
      --token "sys_disk=$disk" \
      --token "sys_time=$time" \
      --token "sys_date=$date" \
      --token "sys_path=$path" \
      --token "sys_zoom=$zoom" \
      --token "sys_prefix=$prefix" \
      >/dev/null 2>&1 || true
  done
}

main_loop() {
  command -v jq >/dev/null 2>&1 || { log "jq not found; install jq to run sysmon"; exit 1; }
  log "sysmon poller started (cadence ${CADENCE_SEC}s, herdr=${HERDR})"
  # Prime immediately so the sidebar never paints empty on first render.
  push_all
  while true; do
    sleep "$CADENCE_SEC"
    push_all
  done
}

spawn() {
  local pid
  if [[ -f "$PIDFILE" ]] && pid=$(cat "$PIDFILE" 2>/dev/null) && kill -0 "$pid" 2>/dev/null; then
    log "poller already running (pid $pid); not respawning"
    exit 0
  fi
  nohup bash "$SCRIPT_DIR/poll.sh" --run </dev/null >>"$LOGFILE" 2>&1 &
  echo $! >"$PIDFILE"
  disown 2>/dev/null || true
  log "spawned poller pid $(cat "$PIDFILE")"
}

stop() {
  local pid
  if [[ -f "$PIDFILE" ]] && pid=$(cat "$PIDFILE" 2>/dev/null) && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null && log "stopped poller pid $pid"
  else
    log "no running poller to stop"
  fi
  rm -f "$PIDFILE"
}

case "${1:-}" in
  --spawn) spawn ;;
  --stop)  stop ;;
  --run|"") main_loop ;;
  *) echo "usage: poll.sh [--spawn|--run|--stop]" >&2; exit 2 ;;
esac