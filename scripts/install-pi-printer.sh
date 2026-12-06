#!/usr/bin/env bash
set -Eeuo pipefail

# Idempotent Raspberry Pi printer backend, hpcups PCL3GUI2 driver, camera, and watchdog setup.
# Invoked automatically by scripts/install-pi.sh; safe to run standalone with sudo.

[[ $EUID -eq 0 ]] || { echo 'Run printer appliance setup with sudo.' >&2; exit 1; }
release=$(cd -- "$(dirname -- "$0")/.." && pwd -P)

ENV_FILE="/etc/hp-printer/printer-recovery.env"
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"

PRINTER_QUEUE="${HP_PRINTER_QUEUE:-HP_DeskJet_4900}"
PRINTER_WIFI_IP="${PRINTER_WIFI_IP:-192.168.5.250}"
BACKEND_URI="${HP_PRINTER_BACKEND_URI:-socket://${PRINTER_WIFI_IP}:9100}"
DRIVER="${HP_PRINTER_DRIVER:-drv:///hpcups.drv/hp-deskjet_4900_series.ppd}"

# 1. Ensure hpcups PCL3GUI2 driver is installed so Pi 4B handles full rasterization & halftoning.
if [[ ! -x /usr/lib/cups/filter/hpcups ]]; then
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends printer-driver-hpcups
fi

# 2. Install ipp-usb quirk for USB fallback stability.
if [[ -f "$release/deploy/ipp-usb-hp-deskjet-4900.conf" && -d /etc/ipp-usb ]]; then
  install -d -m 0755 /etc/ipp-usb/quirks
  install -m 0644 "$release/deploy/ipp-usb-hp-deskjet-4900.conf" /etc/ipp-usb/quirks/hp-deskjet-4900.conf
fi

# 3. Ensure gateway config has direct LAN IPP device_url for concurrent status + pre-wake.
if [[ -f /etc/hp-printer/config.toml ]] && ! grep -q '^device_url' /etc/hp-printer/config.toml; then
  sed -i "/^cups_url/a device_url = \"http://${PRINTER_WIFI_IP}:631/ipp/print\"" /etc/hp-printer/config.toml
fi

# 4. Configure CUPS queue idempotently (preserves queue UUID; avoids reload if already matching).
current_uri=$(lpstat -v "$PRINTER_QUEUE" 2>/dev/null | awk '{print $NF}' || true)
current_nick=$(grep -m1 '^\*NickName:' "/etc/cups/ppd/${PRINTER_QUEUE}.ppd" 2>/dev/null || true)
need_driver_update=0
if [[ "$current_uri" != "$BACKEND_URI" ]]; then
  need_driver_update=1
fi
if [[ "$DRIVER" == *hpcups* && "$current_nick" != *hpcups* ]]; then
  need_driver_update=1
fi

if [[ "$need_driver_update" -eq 1 ]]; then
  if lpstat -p "$PRINTER_QUEUE" 2>/dev/null | grep -q 'now printing'; then
    echo "Queue $PRINTER_QUEUE is currently printing; skipping live driver switch." >&2
  else
    lpadmin -p "$PRINTER_QUEUE" -E \
      -v "$BACKEND_URI" \
      -m "$DRIVER" \
      -o PageSize=A4 \
      -o ColorModel=RGB \
      -o OutputMode=Normal \
      -o printer-error-policy=retry-job
    cupsenable "$PRINTER_QUEUE"
    cupsaccept "$PRINTER_QUEUE"
  fi
fi

# 4b. Tune hpcups PPD for 3-tier IPP cupsPrintQuality (300/600/1200 dpi) and pure-black KGray monochrome.
ppd_file="/etc/cups/ppd/${PRINTER_QUEUE}.ppd"
if [[ -f "$ppd_file" && -f "$release/scripts/tune-hpcups-ppd.py" ]] && grep -q 'hpcups' "$ppd_file"; then
  if lpstat -p "$PRINTER_QUEUE" 2>/dev/null | grep -q 'now printing'; then
    echo "Queue $PRINTER_QUEUE is currently printing; skipping live PPD tuning." >&2
  else
    ppd_state=$(python3 "$release/scripts/tune-hpcups-ppd.py" "$ppd_file")
    if [[ "$ppd_state" == "updated" ]]; then
      rm -f "/var/cache/cups/${PRINTER_QUEUE}.data"
      systemctl restart cups
      lpadmin -p "$PRINTER_QUEUE" \
        -o ColorModel-default=RGB \
        -o Resolution-default=600dpi \
        -o cupsPrintQuality-default=Normal \
        -o print-color-mode-default=color \
        -o print-quality-default=4
      cupsenable "$PRINTER_QUEUE"
      cupsaccept "$PRINTER_QUEUE"
    fi
  fi
fi

# 4c. Keep a non-root readable PPD copy for parallel gateway PDF -> PCL3GUI2 pre-rasterization.
if [[ -f "$ppd_file" && -d /var/lib/hp-printer ]] && id hp-printer >/dev/null 2>&1; then
  install -m 0644 -o root -g hp-printer "$ppd_file" "/var/lib/hp-printer/${PRINTER_QUEUE}.ppd"
fi

# 5. Install and enable non-intrusive recovery watchdog timer (and record cartridge baseline).
install -m 0644 "$release"/deploy/hp-printer-watchdog.{service,timer} /etc/systemd/system/
if [[ -f "$release/scripts/recover-usb-printer.sh" && -n "${PRINTER_ADMIN_PIN:-}" ]]; then
  bash "$release/scripts/recover-usb-printer.sh" --check-cartridge-align --init-baseline || true
fi

# 6. Keep camera service unit synced and restarted when configured on this Pi.
if [[ -f /etc/hp-printer/camera.env ]]; then
  install -m 0644 "$release/deploy/hp-printer-camera.service" /etc/systemd/system/hp-printer-camera.service
fi

systemctl daemon-reload
systemctl enable --now hp-printer-watchdog.timer

if [[ -f /etc/hp-printer/camera.env ]] && systemctl is-enabled hp-printer-camera.service >/dev/null 2>&1; then
  systemctl restart hp-printer-camera.service
fi
