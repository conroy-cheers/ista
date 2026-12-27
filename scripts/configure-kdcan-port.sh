# Sourced by the K+DCAN launcher before Wine starts. Maps COM3, the port that
# ISTA's bundled EdiabasLib.config uses, to the FTDI cable.
#
# Usage: configure_kdcan_port PATH_TO_SYSTEM_REG

configure_kdcan_port() {
  local registry="$1"
  local device="${ISTA_KDCAN_DEVICE:-}"
  local candidate=""

  if [ -z "$device" ]; then
    for candidate in /dev/serial/by-id/usb-FTDI_* /dev/ttyUSB0; do
      if [ -e "$candidate" ]; then
        device="$candidate"
        break
      fi
    done
  fi

  if [ -z "$device" ] || [ ! -e "$device" ]; then
    echo "warning: no K+DCAN cable found${device:+ at $device}; plug it in and restart ISTA, or set ISTA_KDCAN_DEVICE" >&2
    device="${device:-/dev/ttyUSB0}"
  else
    device="$(readlink -f "$device")"
    if [ ! -r "$device" ] || [ ! -w "$device" ]; then
      echo "warning: no permission to open $device; add your user to the '$(stat -c %G "$device")' group and log in again" >&2
    elif ! setserial "$device" low_latency 2>/dev/null; then
      # The FTDI driver otherwise holds short replies for up to 16 ms.
      echo "warning: could not enable low-latency mode on $device" >&2
    fi
  fi
  echo "K+DCAN: COM3 -> $device" >&2

  KDCAN_DEVICE="$device" awk '
    BEGIN {
      header = "[Software\\\\Wine\\\\Ports]"
      entry = "\"COM3\"=\"" ENVIRON["KDCAN_DEVICE"] "\""
    }
    /^\[/ {
      in_ports = (index($0, header) == 1)
      print
      if (in_ports) { print entry; found = 1 }
      next
    }
    in_ports && /^"COM3"=/ { next }
    { print }
    END { if (!found) printf "\n%s\n%s\n", header, entry }
  ' "$registry" > "$registry.kdcan" && mv "$registry.kdcan" "$registry"
}
