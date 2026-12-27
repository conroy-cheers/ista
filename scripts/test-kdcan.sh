#!/usr/bin/env bash
# Runs the packaged EdiabasLib under Wine against a simulated K+DCAN cable.
set -euo pipefail

: "${KDCAN_SMOKE:?KDCAN_SMOKE must name the packaged smoke-test launcher}"
: "${KDCAN_SIMULATOR:?KDCAN_SIMULATOR must name the serial simulator}"
: "${KDCAN_PTY_SHIM:?KDCAN_PTY_SHIM must name the pty modem-line shim}"

artifact_root="${1:-$PWD/artifacts/kdcan-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$artifact_root/state" "$artifact_root/cache"
artifact_root="$(realpath "$artifact_root")"
port="$artifact_root/tty"
serial_log="$artifact_root/serial.jsonl"
result="$artifact_root/state/BMW/ISTA/drive_c/kdcan-smoke/result.txt"
rm -f "$port" "$result"

"$KDCAN_SIMULATOR" --link "$port" --log "$serial_log" &
simulator_pid=$!
trap 'kill "$simulator_pid" 2>/dev/null || true' EXIT
for _ in $(seq 1 50); do
  [ -e "$port" ] && break
  sleep 0.1
done

env -u DISPLAY -u WAYLAND_DISPLAY \
  XDG_DATA_HOME="$artifact_root/state" \
  XDG_CACHE_HOME="$artifact_root/cache" \
  ISTA_KDCAN_DEVICE="$port" \
  LD_PRELOAD="$KDCAN_PTY_SHIM" \
  timeout -k 10 90 "$KDCAN_SMOKE" >"$artifact_root/launcher.log" 2>&1 || true

cat "$result"
status=0
for expected in 'port=ok' 'interface=STD:OBD' 'error=0' 'result.JOB_STATUS=OKAY' 'done'; do
  if ! tr -d '\r' < "$result" | grep -Fxq "$expected"; then
    echo "FAIL: missing '$expected'" >&2
    status=1
  fi
done
[ "$status" -ne 0 ] || echo "K+DCAN smoke test passed; artifacts: $artifact_root"
exit "$status"
