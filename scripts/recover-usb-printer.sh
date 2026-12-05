#!/usr/bin/env bash
set -Eeuo pipefail

# Attempt non-destructive recovery when HP DeskJet 4900 (03f0:041b) wedges its
# IPP-over-USB endpoint. Never touches a healthy printer.

USB_ID="${PRINTER_USB_ID:-03f0:041b}"
PRINTER_WIFI_IP="${PRINTER_WIFI_IP:-192.168.5.250}"
ENV_FILE="/etc/hp-printer/printer-recovery.env"
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"

cdm_curl() {
  local method="$1" path="$2" body="${3:-}"
  local auth_args=()
  if [[ -n "${PRINTER_ADMIN_PIN:-}" ]]; then
    auth_args=(-u "admin:${PRINTER_ADMIN_PIN}")
  fi
  if [[ -n "$body" ]]; then
    curl --noproxy '*' -ksS --max-time 6 -X "$method" "${auth_args[@]}" \
      -H 'Content-Type: application/json' -d "$body" \
      "https://${PRINTER_WIFI_IP}${path}"
  else
    curl --noproxy '*' -ksS --max-time 6 -X "$method" "${auth_args[@]}" \
      "https://${PRINTER_WIFI_IP}${path}"
  fi
}

if [[ "${1:-}" == "--tune-power" ]]; then
  [[ -n "${PRINTER_ADMIN_PIN:-}" ]] || {
    echo "Set PRINTER_ADMIN_PIN=<8-digit cartridge-door PIN> in $ENV_FILE first." >&2
    exit 2
  }
  echo "Updating HP DeskJet 4900 power settings on ${PRINTER_WIFI_IP} (sleep=15m, autoShutdown=false)..."
  cdm_curl PATCH /cdm/power/v1/configuration \
    '{"sleepTimeout":15,"shutdownTimeoutInMinutes":240,"autoShutdownEnabled":"false","shutdownPrevention":"whenPortsAreActive"}'
  echo
  cdm_curl GET /cdm/power/v1/configuration
  echo
  exit 0
fi

ipp_usb_ready() {
  local code
  code=$(curl --noproxy '*' -sS -o /dev/null -w '%{http_code}' --max-time 3 \
    -X POST -H 'Content-Type: application/ipp' \
    --data-binary $'\x02\x00\x00\x0b\x00\x00\x00\x01\x01\x47\x00\x12attributes-charset\x00\x05utf-8\x48\x00\x1battributes-natural-language\x00\x02en\x45\x00\x0bprinter-uri\x00\x1fipp://localhost:60000/ipp/print\x44\x00\x14requested-attributes\x00\x0dprinter-state\x03' \
    http://127.0.0.1:60000/ipp/print 2>/dev/null || echo "000")
  [[ "$code" == "200" ]]
}

if ipp_usb_ready; then
  echo "Printer IPP-over-USB endpoint is healthy."
  exit 0
fi

echo "Printer IPP-over-USB endpoint is unresponsive; trying USB reset ($USB_ID)..."
systemctl stop ipp-usb 2>/dev/null || true
if command -v usbreset >/dev/null 2>&1; then
  usbreset "$USB_ID" || true
fi
sleep 2
systemctl start ipp-usb 2>/dev/null || true

for _ in $(seq 1 8); do
  sleep 2
  if ipp_usb_ready; then
    echo "Recovered via USB reset."
    cupsenable HP_DeskJet_4900 2>/dev/null || true
    exit 0
  fi
done

if [[ -n "${PRINTER_WIFI_IP:-}" && -n "${PRINTER_ADMIN_PIN:-}" ]]; then
  echo "USB reset did not clear printer firmware; attempting CDM soft reboot via Wi-Fi ($PRINTER_WIFI_IP)..."
  cdm_curl PATCH /cdm/reset/v1/systemReset '{"state":"pending","resetLevel":"reboot"}' >/dev/null 2>&1 || true
  for _ in $(seq 1 15); do
    sleep 3
    if ipp_usb_ready; then
      echo "Recovered via Wi-Fi CDM soft reboot."
      cupsenable HP_DeskJet_4900 2>/dev/null || true
      exit 0
    fi
  done
fi

if [[ -n "${SMART_PLUG_CYCLE_CMD:-}" ]]; then
  echo "Executing configured smart-plug AC power cycle..."
  bash -c "$SMART_PLUG_CYCLE_CMD"
  for _ in $(seq 1 20); do
    sleep 3
    if ipp_usb_ready; then
      echo "Recovered via smart-plug AC power cycle."
      cupsenable HP_DeskJet_4900 2>/dev/null || true
      exit 0
    fi
  done
fi

echo "Printer firmware remains wedged on USB; AC power cycle (~30s unplugged) is required." >&2
exit 1
