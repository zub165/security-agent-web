#!/bin/bash
# Security Agent — macOS background monitor.
#
# launchd runs this script once per poll (StartInterval). Each run:
#   * probes Wi-Fi (system_profiler -> ipconfig -> ifconfig -> networksetup)
#     and camera presence (cached for 60s, like the in-app check)
#   * applies the same confirmation / cooldown rules as the Flutter app
#   * announces confirmed changes with a notification and optional webhook
#
# Flags: --interval N --confirmations N --alerts 0|1 --webhook URL --probe
# Env:   SECURITY_AGENT_HOME overrides the state root (used by tests).

set -u
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:$PATH"

INTERVAL=15
CONFIRMATIONS=2
ALERTS=1
WEBHOOK=""
PROBE_ONLY=0

while [ $# -gt 0 ]; do
  case "$1" in
    --interval) INTERVAL="${2:-15}"; shift; [ $# -gt 0 ] && shift ;;
    --confirmations) CONFIRMATIONS="${2:-2}"; shift; [ $# -gt 0 ] && shift ;;
    --alerts) ALERTS="${2:-1}"; shift; [ $# -gt 0 ] && shift ;;
    --webhook) WEBHOOK="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
    --probe) PROBE_ONLY=1; shift ;;
    *) shift ;;
  esac
done

case "$INTERVAL" in ''|*[!0-9]*) INTERVAL=15 ;; esac
[ "$INTERVAL" -lt 2 ] && INTERVAL=2
[ "$INTERVAL" -gt 3600 ] && INTERVAL=3600
case "$CONFIRMATIONS" in ''|*[!0-9]*) CONFIRMATIONS=2 ;; esac
[ "$CONFIRMATIONS" -lt 1 ] && CONFIRMATIONS=1
[ "$CONFIRMATIONS" -gt 10 ] && CONFIRMATIONS=10
[ "$ALERTS" = "1" ] || ALERTS=0

BASE_DIR="${SECURITY_AGENT_HOME:-$HOME/Library/Application Support/Security Agent}"
STATE_DIR="$BASE_DIR/state"
mkdir -p "$STATE_DIR" 2>/dev/null || {
  echo "security-agent: cannot create $STATE_DIR" >&2
  exit 1
}
LOG_FILE="$STATE_DIR/background.log"

log() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
}

trim_log() {
  local size
  [ -f "$LOG_FILE" ] || return 0
  size=$(wc -c < "$LOG_FILE" 2>/dev/null | tr -d ' ')
  case "$size" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$size" -gt 262144 ]; then
    tail -n 200 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && mv "$LOG_FILE.tmp" "$LOG_FILE" 2>/dev/null
  fi
}

# -- Wi-Fi -------------------------------------------------------------------

detect_interface() {
  local cached="$STATE_DIR/wifi.interface" iface=""
  if [ -f "$cached" ]; then
    iface=$(sed -n '1p' "$cached" 2>/dev/null)
    [ -n "$iface" ] && { printf '%s' "$iface"; return; }
  fi
  iface=$(networksetup -listallhardwareports 2>/dev/null | awk '
    /^Hardware Port:/ { port = $0; sub(/^Hardware Port:[ \t]*/, "", port) }
    /^Device:/ && tolower(port) ~ /(wi-?fi|airport)/ { print $2; exit }
  ')
  if [ -z "$iface" ]; then
    iface=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2; exit }')
  fi
  [ -z "$iface" ] && iface="en0"
  printf '%s\n' "$iface" > "$cached" 2>/dev/null
  printf '%s' "$iface"
}

# Mirrors parseAirportProfile() in lib/src/checks/checks_io.dart.
parse_airport() {
  awk '
    function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
    BEGIN { state = "unknown"; ssid = ""; inblock = 0; found = 0 }
    {
      line = $0
      if (!found && tolower(line) ~ /^[[:space:]]*status:/) {
        v = tolower(line); sub(/^[^:]*:/, "", v); v = trim(v)
        if (v ~ /^connected/) { state = "connected"; found = 1 }
        else if (v ~ /^off/ || v ~ /^not connected/) { state = "disconnected"; found = 1 }
      }
      if (ssid == "" && index(line, "Current Network Information") > 0) { inblock = 1; next }
      if (inblock) {
        t = line; sub(/[[:space:]]+$/, "", t)
        if (t ~ /^[[:space:]]*$/) next
        if (t ~ /:[[:space:]]*$/) {
          sub(/^[[:space:]]+/, "", t); sub(/:[[:space:]]*$/, "", t)
          if (t != "" && t != "<redacted>") ssid = t
        }
        inblock = 0
      }
    }
    END { printf "%s\t%s\n", state, ssid }
  '
}

# Mirrors the probe order in _DarwinWifi.run(): an SSID is a nice-to-have, the
# connection state is what matters. Prints "<state>\t<detail>".
probe_wifi() {
  local iface profile parsed state ssid
  iface=$(detect_interface)
  profile=$(system_profiler SPAirPortDataType 2>/dev/null)
  parsed=$(printf '%s\n' "$profile" | parse_airport)
  state="${parsed%%$'\t'*}"
  ssid="${parsed#*$'\t'}"
  [ "$state" = "$parsed" ] && ssid=""

  if [ "$state" = "unknown" ]; then
    local summary active sum_ssid
    summary=$(ipconfig getsummary "$iface" 2>/dev/null)
    active=$(printf '%s\n' "$summary" | awk -F ':' '
      tolower($1) ~ /linkstatusactive/ { gsub(/[[:space:]]/, "", $2); print toupper($2); exit }
    ')
    sum_ssid=$(printf '%s\n' "$summary" | awk -F ':' '
      tolower($1) ~ /^[[:space:]]*ssid[[:space:]]*$/ {
        sub(/^[^:]*:/, ""); gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit
      }
    ')
    [ "$sum_ssid" = "<redacted>" ] && sum_ssid=""
    if [ "$active" = "TRUE" ]; then
      state="connected"
    elif [ "$active" = "FALSE" ]; then
      state="disconnected"
    fi
    [ -z "$ssid" ] && ssid="$sum_ssid"
  fi

  if [ "$state" = "unknown" ]; then
    local cfg
    cfg=$(ifconfig "$iface" 2>/dev/null)
    if printf '%s\n' "$cfg" | grep -qE '^[[:space:]]*status:[[:space:]]*active' &&
      printf '%s\n' "$cfg" | grep -qE '^[[:space:]]*inet[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'; then
      state="connected"
      if [ -z "$ssid" ]; then
        ssid=$(printf '%s\n' "$cfg" | awk '/^[[:space:]]*inet[[:space:]]+/ { print $2; exit }')
      fi
    fi
  fi

  if [ "$state" = "unknown" ]; then
    local ns
    ns=$(networksetup -getairportnetwork "$iface" 2>/dev/null)
    if printf '%s\n' "$ns" | grep -q 'Current Wi-Fi Network:'; then
      state="connected"
      if [ -z "$ssid" ]; then
        ssid=$(printf '%s\n' "$ns" | sed -n 's/^.*Current Wi-Fi Network:[[:space:]]*//p' | sed -n '1p')
      fi
    else
      state="disconnected"
    fi
  fi

  if [ "$state" != "connected" ]; then
    printf 'offline\tNot connected · %s\n' "$iface"
    return
  fi

  local where="${ssid:-Wi-Fi network}"
  if nc -z -w 2 1.1.1.1 53 >/dev/null 2>&1; then
    printf 'online\t%s · %s\n' "$where" "$iface"
  else
    printf 'degraded\t%s · %s · no internet\n' "$where" "$iface"
  fi
}

# -- Camera ------------------------------------------------------------------

# Mirrors parseSystemProfilerCameras() in lib/src/checks/checks_io.dart.
parse_cameras() {
  awk '
    BEGIN { n = 0; models = 0 }
    /^    [^[:space:]].*:[[:space:]]*$/ {
      name = $0
      sub(/^[[:space:]]+/, "", name)
      sub(/:[[:space:]]*$/, "", name)
      if (name != "" && tolower(name) != "camera") names[n++] = name
    }
    /^[[:space:]]*Model ID:/ { models++ }
    END {
      if (n == 0) { for (i = 0; i < models; i++) names[n++] = "camera" }
      for (i = 0; i < n; i++) printf "%s%s", (i ? ", " : ""), names[i]
    }
  '
}

# system_profiler is slow, so results are reused for 60s.
probe_camera() {
  local now out detail cache="$STATE_DIR/camera.cache" ts cached
  now=$(date +%s)
  if [ -f "$cache" ]; then
    ts=$(sed -n '1p' "$cache" 2>/dev/null)
    case "$ts" in
      ''|*[!0-9]*) ;;
      *)
        if [ $((now - ts)) -ge 0 ] && [ $((now - ts)) -lt 60 ]; then
          cached=$(sed -n '2p' "$cache" 2>/dev/null)
          if [ -n "$cached" ]; then
            printf '%s\n' "$cached"
            return
          fi
        fi
        ;;
    esac
  fi

  out=$(system_profiler SPCameraDataType 2>/dev/null) || {
    printf 'unknown\tCamera enumeration failed\n'
    return
  }
  detail=$(printf '%s\n' "$out" | parse_cameras)
  if [ -n "$detail" ]; then
    printf '%s\n%s\t%s\n' "$now" "online" "$detail" > "$cache.tmp" 2>/dev/null &&
      mv "$cache.tmp" "$cache" 2>/dev/null
    printf 'online\t%s\n' "$detail"
  else
    printf '%s\n%s\t%s\n' "$now" "offline" "No camera detected" > "$cache.tmp" 2>/dev/null &&
      mv "$cache.tmp" "$cache" 2>/dev/null
    printf 'offline\t%s\n' "No camera detected"
  fi
}

# -- Alerts ------------------------------------------------------------------

json_escape() {
  JSON_A="$1" JSON_B="${2:-}" awk '
    function esc(s,   out, i, c) {
      out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\") out = out "\\\\"
        else if (c == "\"") out = out "\\\""
        else if (c == "\t") out = out " "
        else if (c == "\r") out = out ""
        else if (c == "\n") out = out "\\n"
        else out = out c
      }
      return out
    }
    BEGIN { printf "%s%s", esc(ENVIRON["JSON_A"]), esc(ENVIRON["JSON_B"]) }
  '
}

notify() {
  local title="$1" message="$2" sound="$3"
  osascript - "$title" "$message" "$sound" >/dev/null 2>&1 <<'APPLESCRIPT'
on run argv
  set theTitle to item 1 of argv
  set theMessage to item 2 of argv
  set theSound to item 3 of argv
  if theSound is "" then
    display notification theMessage with title "Security Agent" subtitle theTitle
  else
    display notification theMessage with title "Security Agent" subtitle theTitle sound name theSound
  end if
end run
APPLESCRIPT
}

send_webhook() {
  local title="$1" message="$2" urgent="$3"
  [ -n "$WEBHOOK" ] || return 0
  local t m host payload
  t=$(json_escape "$title")
  m=$(json_escape "$message")
  host=$(printf '%s' "$WEBHOOK" | sed -E 's#^[a-zA-Z]+://([^/@]*@)?([^/:]+).*#\2#')
  if printf '%s' "$host" | grep -q 'slack\.com'; then
    payload=$(printf '{"text":"*%s*\\n%s"}' "$t" "$m")
  elif printf '%s' "$host" | grep -qE 'discord(app)?\.com'; then
    payload=$(printf '{"content":"**%s**\\n%s"}' "$t" "$m")
  else
    payload=$(printf '{"source":"security-agent","title":"%s","message":"%s","urgent":%s,"timestamp":"%s"}' \
      "$t" "$m" "$urgent" "$(date -u '+%Y-%m-%dT%H:%M:%S.000Z')")
  fi
  if ! curl -fsS -m 8 -H 'Content-Type: application/json' -d "$payload" "$WEBHOOK" >/dev/null 2>&1; then
    log "webhook failed for: $title"
  fi
}

# -- Confirmation state machine (mirrors MonitorController._evaluate) --------

evaluate() {
  local id="$1" label="$2" state="$3" detail="$4"
  [ -n "$state" ] || return 0
  [ "$state" = "unknown" ] && { log "$id: probe unclear ($detail)"; return 0; }

  local cfile="$STATE_DIR/$id.confirmed" pfile="$STATE_DIR/$id.pending"
  local confirmed="" pending=0
  [ -f "$cfile" ] && confirmed=$(sed -n '1p' "$cfile" 2>/dev/null)
  [ -f "$pfile" ] && pending=$(sed -n '1p' "$pfile" 2>/dev/null)
  case "$pending" in ''|*[!0-9]*) pending=0 ;; esac

  # First successful reading: baseline, no alert.
  if [ -z "$confirmed" ]; then
    printf '%s\n' "$state" > "$cfile"
    return 0
  fi

  # Matches what is already confirmed: reset any pending streak.
  if [ "$state" = "$confirmed" ]; then
    [ "$pending" != "0" ] && printf '0\n' > "$pfile"
    return 0
  fi

  pending=$((pending + 1))
  if [ "$pending" -lt "$CONFIRMATIONS" ]; then
    printf '%s\n' "$pending" > "$pfile"
    return 0
  fi
  printf '0\n' > "$pfile"
  printf '%s\n' "$state" > "$cfile"
  [ "$ALERTS" = "1" ] || return 0

  local kind="offline"
  [ "$state" = "online" ] && kind="recovered"
  [ "$state" = "degraded" ] && kind="degraded"
  local afile="$STATE_DIR/$id.$kind.last_alert"
  local now last=0
  now=$(date +%s)
  [ -f "$afile" ] && last=$(sed -n '1p' "$afile" 2>/dev/null)
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  [ $((now - last)) -lt 60 ] && return 0
  printf '%s\n' "$now" > "$afile"

  local title message sound="" urgent="true"
  case "$kind" in
    recovered)
      title="$label recovered"
      message="$label is back online. $detail"
      urgent="false"
      ;;
    degraded)
      title="$label degraded"
      message="$label is connected but degraded. $detail"
      ;;
    *)
      title="$label offline"
      message="$label went offline. $detail"
      sound="Basso"
      ;;
  esac
  log "alert: $title — $message"
  notify "$title" "$message" "$sound"
  send_webhook "$title" "$message" "$urgent"
}

# -- Main --------------------------------------------------------------------

trim_log

WIFI_RESULT=$(probe_wifi)
CAMERA_RESULT=$(probe_camera)

if [ "$PROBE_ONLY" = "1" ]; then
  printf 'wifi\t%s\ncamera\t%s\n' "$WIFI_RESULT" "$CAMERA_RESULT"
  exit 0
fi

WIFI_STATE="${WIFI_RESULT%%$'\t'*}"
WIFI_DETAIL="${WIFI_RESULT#*$'\t'}"
[ "$WIFI_STATE" = "$WIFI_RESULT" ] && WIFI_DETAIL=""
CAMERA_STATE="${CAMERA_RESULT%%$'\t'*}"
CAMERA_DETAIL="${CAMERA_RESULT#*$'\t'}"
[ "$CAMERA_STATE" = "$CAMERA_RESULT" ] && CAMERA_DETAIL=""

evaluate wifi "Wi-Fi" "$WIFI_STATE" "$WIFI_DETAIL"
evaluate camera "Camera" "$CAMERA_STATE" "$CAMERA_DETAIL"
