#!/usr/bin/env bash
set -euo pipefail
umask 022

[[ $EUID -eq 0 ]] || { echo "Run this printer network setup with sudo." >&2; exit 1; }
[[ $# -ge 1 && $# -le 2 ]] || { echo "Usage: $0 CAMPUS_IPV4:UDP_PORT [EXISTING_WG_INTERFACE]" >&2; exit 1; }
endpoint=$1
interface=${2:-icthub-campus}
pool=192.168.99.128/25
release=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
[[ -x /opt/hp-printer/current/.venv/bin/python ]] || { echo "Install the printer gateway first." >&2; exit 1; }
command -v wg >/dev/null
port=$(python3 - "$endpoint" "$interface" <<'PY'
import ipaddress
import re
import sys

host, port = sys.argv[1].rsplit(":", 1)
if (not ipaddress.IPv4Address(host).is_private or not 1 <= int(port) <= 65535
        or not re.fullmatch(r"[A-Za-z0-9_-]{1,15}", sys.argv[2])):
    sys.exit("A private IPv4 endpoint and valid WireGuard interface are required.")
print(port)
PY
)

if [[ $# == 1 ]]; then
    command -v wg-quick >/dev/null
    profile="/etc/wireguard/$interface.conf"
    install -d -m 0700 /etc/wireguard
    if [[ ! -e $profile ]]; then
        if wg show all listen-port | awk -v port="$port" '$2 == port { used = 1 } END {exit !used}'; then
            echo "UDP port $port is already bound. Pass the existing interface or choose a dedicated port." >&2
            exit 1
        fi
        (umask 077; printf "[Interface]\nAddress = 192.168.99.1/24\nListenPort = %s\nPrivateKey = %s\n" \
            "$port" "$(wg genkey)" > "$profile")
    fi
    systemctl enable --now "wg-quick@$interface.service"
else
    wg show "$interface" public-key >/dev/null
fi

if command -v ufw >/dev/null && LC_ALL=C ufw status | grep -Fq 'Status: active'; then
    if [[ $# == 1 ]]; then
        ufw allow "$port/udp" comment 'ICTHub printer campus VPN'
    fi
    ufw insert 1 allow in on "$interface" proto tcp from "$pool" to 192.168.5.200 port 8875 \
        comment 'ICTHub managed printer peers'
    ufw insert 2 deny in on "$interface" from "$pool" comment 'ICTHub peer scope'
fi

printf 'CAMPUS_INTERFACE=%s\nCAMPUS_ENDPOINT=%s\nCAMPUS_POOL=%s\n' "$interface" "$endpoint" "$pool" \
    > /etc/hp-printer/campus.env
install -m 0644 "$release/deploy/hp-printer-campus.service" /etc/systemd/system/hp-printer-campus.service
python3 - <<'PY'
import re
from pathlib import Path

config = Path("/etc/hp-printer/config.toml")
data = config.read_text()
if re.search(r"(?m)^campus_enrollment\s*=", data):
    data = re.sub(r"(?m)^campus_enrollment\s*=.*$", "campus_enrollment = true", data)
else:
    data = data.replace("[gateway]\n", "[gateway]\ncampus_enrollment = true\n", 1)
config.write_text(data)
PY
systemctl daemon-reload
systemctl enable --now hp-printer-campus.service
systemctl restart hp-printer.service
