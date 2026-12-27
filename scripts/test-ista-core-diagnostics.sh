#!/usr/bin/env bash
set -euo pipefail

: "${ISTA_EXECUTABLE:?ISTA_EXECUTABLE must name the packaged ISTA launcher}"
: "${ISTA_SIMULATOR:?ISTA_SIMULATOR must name the ENET/vcan simulator}"
: "${ISTA_WINESERVER:?ISTA_WINESERVER must name the package runtime wineserver}"

artifact_root="${1:-$PWD/artifacts/core-diagnostics-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$artifact_root"
artifact_root="$(realpath "$artifact_root")"

display_number="${ISTA_TEST_DISPLAY:-97}"
display=":$display_number"
state_home="${ISTA_TEST_STATE_HOME:-$artifact_root/state}"
cache_home="${ISTA_TEST_CACHE_HOME:-$artifact_root/cache}"
mkdir -p "$state_home" "$cache_home"
state_home="$(realpath "$state_home")"
cache_home="$(realpath "$cache_home")"

ista_executable="${ISTA_DIRECT_ENET_EXECUTABLE:-$ISTA_EXECUTABLE}"
simulator_log="$artifact_root/enet-vcan.jsonl"
ready_file="$artifact_root/simulator.ready"
metrics_file="$artifact_root/metrics.json"
launch_marker="$artifact_root/launch.marker"

milliseconds_now() {
  date +%s%3N
}

elapsed_since() {
  local start="$1"
  echo $(( $(milliseconds_now) - start ))
}

xvfb_pid=""
openbox_pid=""
simulator_pid=""
ista_group_pid=""

terminate_process_group() {
  local group_pid="$1"
  [ -n "$group_pid" ] || return 0
  kill -TERM -- "-$group_pid" 2>/dev/null || true
  for _ in $(seq 1 20); do
    kill -0 -- "-$group_pid" 2>/dev/null || return 0
    sleep 0.5
  done
  kill -KILL -- "-$group_pid" 2>/dev/null || true
}

terminate_wine_prefix() {
  local wineprefix="$1"

  [ -n "$wineprefix" ] || return 0
  env WINEPREFIX="$wineprefix" WINEARCH=wow64 \
    "$ISTA_WINESERVER" -k 2>/dev/null || true
}

cleanup() {
  local status=$?
  local session_env="$state_home/BMW/ISTA/.nix-overlayfs/session-env"
  local test_wineprefix=""
  trap - EXIT INT TERM
  if [ -f "$session_env" ]; then
    test_wineprefix="$(sed -n 's/^WINEPREFIX=//p' "$session_env")"
  fi
  terminate_wine_prefix "$test_wineprefix"
  terminate_process_group "$ista_group_pid"
  [ -z "$simulator_pid" ] || kill "$simulator_pid" 2>/dev/null || true
  [ -z "$openbox_pid" ] || kill "$openbox_pid" 2>/dev/null || true
  [ -z "$xvfb_pid" ] || kill "$xvfb_pid" 2>/dev/null || true
  wait "$simulator_pid" "$openbox_pid" "$xvfb_pid" 2>/dev/null || true
  exit "$status"
}
trap cleanup EXIT INT TERM

if xdpyinfo -display "$display" >/dev/null 2>&1; then
  echo "Display $display is already in use; set ISTA_TEST_DISPLAY to a free number" >&2
  exit 2
fi

if ! ip link show vcan0 >/dev/null 2>&1; then
  echo "vcan0 is missing; run ./scripts/setup-vcan.sh first" >&2
  exit 2
fi

Xvfb "$display" -screen 0 1920x1080x24 -nolisten tcp >"$artifact_root/xvfb.log" 2>&1 &
xvfb_pid=$!
for _ in $(seq 1 50); do
  xdpyinfo -display "$display" >/dev/null 2>&1 && break
  sleep 0.1
done
xdpyinfo -display "$display" >/dev/null

DISPLAY="$display" openbox >"$artifact_root/openbox.log" 2>&1 &
openbox_pid=$!

"$ISTA_SIMULATOR" --log "$simulator_log" --ready-file "$ready_file" \
  >"$artifact_root/simulator.stdout.log" 2>&1 &
simulator_pid=$!
for _ in $(seq 1 100); do
  [ -e "$ready_file" ] && break
  kill -0 "$simulator_pid" 2>/dev/null || {
    echo "The ENET simulator exited before becoming ready" >&2
    exit 1
  }
  sleep 0.1
done
[ -e "$ready_file" ]

touch "$launch_marker"
launch_started_ms="$(milliseconds_now)"
env -u WAYLAND_DISPLAY \
DISPLAY="$display" \
XDG_DATA_HOME="$state_home" \
XDG_CACHE_HOME="$cache_home" \
setsid "$ista_executable" >"$artifact_root/ista.stdout.log" 2>&1 &
ista_group_pid=$!

ista_window=""
for _ in $(seq 1 180); do
  ista_window="$(DISPLAY="$display" xdotool search --onlyvisible --name '^ISTA$' 2>/dev/null | tail -n 1 || true)"
  [ -n "$ista_window" ] && break
  kill -0 "$ista_group_pid" 2>/dev/null || {
    echo "ISTA exited before its main window appeared" >&2
    exit 1
  }
  sleep 1
done
[ -n "$ista_window" ] || {
  echo "Timed out waiting for the ISTA main window" >&2
  exit 1
}
window_visible_ms="$(elapsed_since "$launch_started_ms")"

raise_ista() {
  local current_window=""
  current_window="$(DISPLAY="$display" xdotool search --onlyvisible --name '^ISTA$' 2>/dev/null | tail -n 1 || true)"
  if [ -n "$current_window" ]; then
    ista_window="$current_window"
  fi
  DISPLAY="$display" xdotool windowraise "$ista_window" 2>/dev/null || true
}

click_ista() {
  local x="$1"
  local y="$2"
  raise_ista
  if ! DISPLAY="$display" xdotool mousemove --window "$ista_window" "$x" "$y" click 1 2>/dev/null; then
    sleep 1
    raise_ista
    DISPLAY="$display" xdotool mousemove --window "$ista_window" "$x" "$y" click 1
  fi
}

capture() {
  local name="$1"
  local X="" Y="" WIDTH="" HEIGHT=""
  DISPLAY="$display" import -window root "$artifact_root/$name.png"
  if [ -n "${ista_window:-}" ] \
    && eval "$(DISPLAY="$display" xdotool getwindowgeometry --shell "$ista_window" 2>/dev/null)" \
    && [ -n "$WIDTH" ] && [ -n "$HEIGHT" ]; then
    magick "$artifact_root/$name.png" \
      -crop "${WIDTH}x${HEIGHT}+${X}+${Y}" +repage -resize 200% \
      "$artifact_root/$name-ocr.png"
    tesseract "$artifact_root/$name-ocr.png" "$artifact_root/$name" --psm 6 2>/dev/null
    rm -f "$artifact_root/$name-ocr.png"
  else
    tesseract "$artifact_root/$name.png" "$artifact_root/$name" 2>/dev/null
  fi
}

wait_for_ocr() {
  local name="$1"
  local pattern="$2"
  local timeout="$3"
  local deadline=$((SECONDS + timeout))
  while [ "$SECONDS" -lt "$deadline" ]; do
    capture "$name"
    if rg -qi "$pattern" "$artifact_root/$name.txt"; then
      return 0
    fi
    sleep 4
  done
  echo "Timed out waiting for OCR pattern '$pattern' in $name.png" >&2
  return 1
}

wait_for_main_idle() {
  local deadline=$((SECONDS + 120))
  while [ "$SECONDS" -lt "$deadline" ]; do
    capture main-window
    if rg -qi 'Workshop system' "$artifact_root/main-window.txt" \
      && ! rg -qi 'Ongoing background|It will take a moment' "$artifact_root/main-window.txt"; then
      return 0
    fi
    sleep 2
  done
  echo "Timed out waiting for the ISTA main window to become idle" >&2
  return 1
}

wait_for_fault_memory_screen() {
  local deadline=$((SECONDS + 60))
  while [ "$SECONDS" -lt "$deadline" ]; do
    DISPLAY="$display" import -window root "$artifact_root/fault-memory.png"
    magick "$artifact_root/fault-memory.png" \
      -crop 1000x400+450+300 -resize 300% \
      "$artifact_root/fault-memory-ocr.png"
    tesseract "$artifact_root/fault-memory-ocr.png" \
      "$artifact_root/fault-memory" 2>/dev/null
    if rg -qi 'Vehicle test.*fault memory' "$artifact_root/fault-memory.txt"; then
      return 0
    fi
    # A warm ISTA cache can complete the visible reading-fault-memory phase
    # between screenshots. Its operation milestone is durable and is checked
    # again below before the run is accepted.
    if [ -n "${operation_log:-}" ] \
      && rg -q --text 'TransactionCalculateCombinedFaults\.PreExecute' \
        "$operation_log" 2>/dev/null; then
      return 0
    fi
    sleep 2
  done
  echo "Timed out waiting for the vehicle-test fault-memory screen" >&2
  return 1
}

wait_for_ocr main-window 'Workshop system' 120
wait_for_main_idle
main_ready_ms="$(elapsed_since "$launch_started_ms")"

# Operations -> Read Out Vehicle Data -> Complete Identification.
click_ista 72 165
sleep 2
click_ista 232 243
wait_for_ocr read-out-vehicle-data 'Vehicle Data' 30
click_ista 789 784
discovery_deadline=$((SECONDS + 60))
while [ "$SECONDS" -lt "$discovery_deadline" ]; do
  if jq -e 'select(.event == "discovery-tx" and .vin == "WBA3A5C5XDF352534")' \
    "$simulator_log" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
sleep 3
capture connection-manager
jq -e 'select(.event == "discovery-tx" and .vin == "WBA3A5C5XDF352534")' \
  "$simulator_log" >/dev/null

# Select the ENET fixture and connect.
click_ista 452 189
sleep 1
identification_started_ms="$(milliseconds_now)"
click_ista 942 775
wait_for_ocr vehicle-details 'F352534.*328i|328i.*F352534' 120

operation_log_root="$state_home/BMW/ISTA/drive_c/ProgramData/BMW/ISPI/logs/TRIC/ISTA"
operation_log=""
identification_deadline=$((SECONDS + 120))
while [ "$SECONDS" -lt "$identification_deadline" ]; do
  operation_log="$(find "$operation_log_root" -type f -name '*_IstaOperation.log' \
    -newer "$launch_marker" -printf '%T@ %p\n' 2>/dev/null \
    | sort -n | tail -n 1 | cut -d' ' -f2-)"
  if [ -n "$operation_log" ] \
    && rg -q --text "Change state from '#VehicleIdent/running' to '#VehicleIdent/finished'" \
      "$operation_log" 2>/dev/null; then
    break
  fi
  sleep 3
done
rg -q --text "Change state from '#VehicleIdent/running' to '#VehicleIdent/finished'" \
  "$operation_log"

# The standalone build pads interaction titles with NUL characters. Native
# Windows WPF hides them, but Wine renders each control character as a square.
# Connection Manager and the initial progress dialogs have all registered by
# this point, so fail near the visual regression instead of much later.
operation_log_nul_count="$(tr -cd '\000' < "$operation_log" | wc -c)"
if [ "$operation_log_nul_count" -ne 0 ]; then
  echo "Interaction operation log contains $operation_log_nul_count unexpected NUL bytes" >&2
  exit 1
fi
identification_ms="$(elapsed_since "$identification_started_ms")"
sleep 5
capture vehicle-details

# The VCM response should produce a populated F30 topology.
click_ista 507 195
topology_deadline=$((SECONDS + 60))
healthy_topology_pixels=0
while [ "$SECONDS" -lt "$topology_deadline" ]; do
  capture control-unit-tree
  healthy_topology_pixels="$(magick "$artifact_root/control-unit-tree.png" -format %c histogram:info:- \
    | awk '/#33CC00/{gsub(":", "", $1); print $1}')"
  if [ "${healthy_topology_pixels:-0}" -gt 500 ] \
    && rg -qi 'Control unit' "$artifact_root/control-unit-tree.txt"; then
    break
  fi
  sleep 2
done
[ "${healthy_topology_pixels:-0}" -gt 500 ]
rg -qi 'Control unit' "$artifact_root/control-unit-tree.txt"
jq -e 'select(.event == "hsfz-tx" and .source == "0x10" and .payload == "623f07000410401272")' \
  "$simulator_log" >/dev/null

# Open a vehicle-specific information result and wait for WebView2 content,
# not merely the WPF document shell.
click_ista 79 195
sleep 2
click_ista 937 786
sleep 10
click_ista 44 329
sleep 4
click_ista 252 399
sleep 6
click_ista 752 438
sleep 2
document_started_ms="$(milliseconds_now)"
click_ista 937 786
sleep 2
document_deadline=$((SECONDS + 90))
while [ "$SECONDS" -lt "$document_deadline" ]; do
  capture diagnostic-document
  # OCR only the embedded WebView2 viewport (below the teal WPF header bar
  # and above the bottom Close button) so the WPF title cannot satisfy the check.
  doc_X="" doc_Y="" doc_WIDTH="" doc_HEIGHT=""
  if eval "$(DISPLAY="$display" xdotool getwindowgeometry --shell "$ista_window" 2>/dev/null | sed 's/^/doc_/')" \
    && [ -n "$doc_WIDTH" ] && [ -n "$doc_HEIGHT" ]; then
    magick "$artifact_root/diagnostic-document.png" \
      -crop "$((doc_WIDTH - 20))x$((doc_HEIGHT - 240))+$((doc_X + 10))+$((doc_Y + 170))" +repage -resize 200% \
      "$artifact_root/diagnostic-document-body-ocr.png"
    tesseract "$artifact_root/diagnostic-document-body-ocr.png" \
      "$artifact_root/diagnostic-document-body" --psm 6 2>/dev/null
    rm -f "$artifact_root/diagnostic-document-body-ocr.png"
    if rg -qi 'Danger of injury' "$artifact_root/diagnostic-document-body.txt" \
      && ! rg -qi 'Collapse all' "$artifact_root/diagnostic-document.txt"; then
      break
    fi
  fi
  sleep 4
done
rg -qi 'Danger of injury' "$artifact_root/diagnostic-document-body.txt" \
  && ! rg -qi 'Collapse all' "$artifact_root/diagnostic-document.txt"
document_render_ms="$(elapsed_since "$document_started_ms")"

# Return to Vehicle information and start the actual vehicle-test workflow.
click_ista 945 796
sleep 3
click_ista 222 141
sleep 2
click_ista 79 195
sleep 2
vehicle_test_started_ms="$(milliseconds_now)"
click_ista 794 786
wait_for_fault_memory_screen

# Direct ENET has no terminal-voltage line. Acknowledge the expected warning;
# this click is harmless if ISTA has already advanced past it.
click_ista 657 585

fault_deadline=$((SECONDS + 180))
while [ "$SECONDS" -lt "$fault_deadline" ]; do
  if rg -q --text 'TransactionCalculateCombinedFaults\.PreExecute' \
    "$operation_log" 2>/dev/null; then
    break
  fi
  sleep 3
done
rg -q --text 'TransactionCalculateCombinedFaults\.PreExecute' \
  "$operation_log"
vehicle_test_ms="$(elapsed_since "$vehicle_test_started_ms")"
capture fault-memory-result

# Diagnostic-only means no vendor PSdZ service startup was entered.
if rg -q --text 'ProgrammingService\.StartPsdzService' \
  "$(dirname "$operation_log")" -g '*.log' 2>/dev/null; then
  echo "Unexpected PSdZ programming-service startup" >&2
  exit 1
fi

# Check again after the later progress interactions have registered.
operation_log_nul_count="$(tr -cd '\000' < "$operation_log" | wc -c)"
if [ "$operation_log_nul_count" -ne 0 ]; then
  echo "Interaction operation log contains $operation_log_nul_count unexpected NUL bytes" >&2
  exit 1
fi

# Retain compact machine-readable evidence beside the screenshots and logs.
jq -n \
  --argjson windowVisibleMs "$window_visible_ms" \
  --argjson mainReadyMs "$main_ready_ms" \
  --argjson identificationMs "$identification_ms" \
  --argjson documentRenderMs "$document_render_ms" \
  --argjson vehicleTestMs "$vehicle_test_ms" \
  '{schema:"ista-performance-metrics-v1", windowVisibleMs:$windowVisibleMs, mainReadyMs:$mainReadyMs, identificationMs:$identificationMs, documentRenderMs:$documentRenderMs, vehicleTestMs:$vehicleTestMs}' \
  >"$metrics_file"

jq -n \
  --arg vin 'WBA3A5C5XDF352534' \
  --arg display "$display" \
  --arg result 'passed' \
  '{schema:"ista-core-diagnostics-result-v1", result:$result, vin:$vin, display:$display, checks:["ENET discovery","offline VIN resolution","control-unit tree","diagnostic document rendering","fault-memory calculation","NUL-free interaction titles","no PSdZ startup"]}' \
  >"$artifact_root/result.json"

echo "ISTA core diagnostic regression passed; artifacts: $artifact_root"
