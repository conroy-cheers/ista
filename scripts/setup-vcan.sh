#!/usr/bin/env bash
set -euo pipefail

interface="${1:-vcan0}"

sudo -n modprobe vcan
if ! ip link show "$interface" >/dev/null 2>&1; then
  sudo -n ip link add dev "$interface" type vcan
fi
sudo -n ip link set up "$interface"
ip -details link show "$interface"
