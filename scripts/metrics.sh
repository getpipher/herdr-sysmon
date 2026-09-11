#!/usr/bin/env bash
# metrics.sh — one collector per sidebar token. Sourced by poll.sh.
#
# Contract: every function returns a non-empty string on stdout, or a fallback.
# Never empty — Herdr drops a sidebar row when ALL its tokens are empty, which
# would cause a visible flicker. Collectors fall back to "--" on any failure.

# CPU usage as 0-100% (100 - idle) from a single top sample.
# -n0 suppresses the process list for speed; -l1 is one sample (since-boot
# average is fine for a glance metric and avoids a 1s latency penalty).
sys_cpu() {
  top -l1 -n0 2>/dev/null | awk '
    /CPU usage/ {
      gsub(/%/, "", $7)          # "80%" -> "80"  (idle is field 7)
      printf "%.0f%%", (100 - ($7 + 0))
    }' || echo "--"
  # if awk matched nothing, top produced no line — guarantee non-empty
}

# Active + wired pages -> GB. Ported 1:1 from ~/dotfiles/tmux/memory.sh.
# macOS page size is 16384 bytes (Apple Silicon / APFS).
sys_mem() {
  vm_stat 2>/dev/null | awk '
    /Pages active/     { active = $3 }
    /Pages wired down/ { wired  = $4 }
    END {
      gsub(/\./, "", active)
      gsub(/\./, "", wired)
      printf "%.1fGB", (active + wired) * 16384 / 1073741824
    }' || echo "--"
}

# Battery percentage + Nerd Font glyph. Charging state overrides the level glyph.
sys_batt() {
  local line pct charging icon
  line=$(pmset -g batt 2>/dev/null | grep -iE 'InternalBattery|Battery')
  pct=$(echo "$line" | grep -oE '[0-9]+%' | head -1 | tr -d '%')
  charging=$(echo "$line" | grep -oiE 'AC Power|charged')

  if [[ -z "$pct" ]]; then
    echo "--"; return
  fi

  if [[ -n "$charging" ]]; then
    icon="󰂊"                      # charging
  elif (( pct >= 90 )); then icon="󰂂"
  elif (( pct >= 70 )); then icon="󰂁"
  elif (( pct >= 50 )); then icon="󰁿"
  elif (( pct >= 30 )); then icon="󰁾"
  else                        icon="󰁻"; fi

  echo "${icon} ${pct}%"
}

# Online/offline via a 2s ping to a stable anycast resolver.
sys_net() {
  if ping -c1 -t2 1.1.1.1 >/dev/null 2>&1; then
    echo "󰖩 on"
  else
    echo "󰖪 off"
  fi
}

# Free space on the home filesystem, e.g. "128Gi". Mirrors the tmux df widget.
sys_disk() {
  df -h ~ 2>/dev/null | awk 'NR==2 { print $4 }'
  # NR==2 is the data row on macOS df -h output; empty if df failed (caller guards)
}

# Clock split for the narrow sidebar: $sys_time is just HH:MM so it fits a
# crowded row, and $sys_date carries the weekday/month/day on its own row.
# The tmux original packed all of this into one wide status-bar field; the
# sidebar is narrower, so we separate them to avoid truncation.
sys_time() {
  date "+%H:%M"
}

sys_date() {
  date "+%a %b %d"
}

# GPU utilization as 0-100% — rootless via the IORegistry.
# Uses the bundled gpu-util helper (pure IOKit user-space API, no sudo,
# no powermetrics). Searches for the accelerator's PerformanceStatistics
# property instead of matching a chip-specific class name, so it works
# across GPU generations. Falls back to "--" like every other collector.
sys_gpu() {
  local pct
  pct=$("$SYSMON_ROOT/bin/gpu-util" 2>/dev/null)
  if [[ "$pct" =~ ^[0-9]+$ ]]; then
    printf "%s%%" "$pct"
  else
    echo "--"
  fi
}

# Focused pane cwd, basename only

# Focused pane cwd, basename only, truncated to 32 chars with leading ellipsis.
# Mirrors the tmux #{=/-32/...:#{b:pane_current_path}} status-left widget.
# Best-effort: the `pane current` JSON shape is not fully documented; we try
# the likely fields and fall back to "--" so the row never disappears.
sys_path() {
  local cwd base
  cwd=$("$HERDR" pane current 2>/dev/null \
        | jq -r '.result.pane.cwd // .result.pane.path // .cwd // empty' 2>/dev/null)
  if [[ -z "$cwd" ]]; then
    echo "--"; return
  fi
  base="${cwd##*/}"
  [[ -z "$base" ]] && base="~"
  if ((${#base} > 32)); then base="…${base: -31}"; fi
  echo "$base"
}

# Zoom flag of the focused pane. Empty string when not zoomed (matches tmux,
# which shows nothing unless window_zoomed_flag is set). The row stays visible
# via sys_path, so an empty zoom token is safe.
sys_zoom() {
  local z
  # Zoom state lives on the tab layout, not the pane itself.
  z=$("$HERDR" pane layout 2>/dev/null \
      | jq -r '.result.layout.zoomed // empty' 2>/dev/null)
  if [[ "$z" == "true" ]]; then echo " zoom "; else echo ""; fi
}

# Prefix-active indicator. v0.1: not surfaced via a stable CLI field, so left
# empty. v0.2 will subscribe to a socket event and flip a token. The row
# persists via sys_path in the meantime.
sys_prefix() {
  echo ""
}