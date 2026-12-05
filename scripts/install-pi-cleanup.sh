#!/usr/bin/env bash
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo 'Install printer storage maintenance with sudo.' >&2; exit 1; }
release=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
# This Pi is the printer appliance. Leave another printer's retention policy alone.
if [[ $(lpstat -p | awk '$1 == "printer" {print $2}') == HP_DeskJet_4900 ]]; then
    cupsctl PreserveJobFiles=3600 PreserveJobHistory=604800 MultipleOperationTimeout=600
fi
install -m 0644 "$release"/deploy/hp-printer-cleanup.{service,timer} /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now hp-printer-cleanup.timer
