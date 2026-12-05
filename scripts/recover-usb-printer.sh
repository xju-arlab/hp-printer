#!/usr/bin/env bash
set -Eeuo pipefail

# Non-intrusive recovery watchdog for HP DeskJet 4900 (LAN IPP 192.168.5.250 + USB 03f0:041b).
# In --watchdog mode, does nothing while CUPS is idle so the printer can stay asleep.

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

ipp_probe() {
  local url="$1"
  local uri="${url/http:\/\//ipp:\/\/}"
  local code
  code=$(curl --noproxy '*' -sS -o /dev/null -w '%{http_code}' --max-time 4 \
    -X POST -H 'Content-Type: application/ipp' \
    --data-binary $'\x02\x00\x00\x0b\x00\x00\x00\x01\x01\x47\x00\x12attributes-charset\x00\x05utf-8\x48\x00\x1battributes-natural-language\x00\x02en\x45\x00\x0bprinter-uri\x00\x1fipp://localhost:60000/ipp/print\x44\x00\x14requested-attributes\x00\x0dprinter-state\x03' \
    "$url" 2>/dev/null || echo "000")
  [[ "$code" == "200" ]]
}

printer_lan_ready() {
  ipp_probe "http://${PRINTER_WIFI_IP}:631/ipp/print"
}

ipp_usb_ready() {
  ipp_probe "http://127.0.0.1:60000/ipp/print"
}

if [[ "${1:-}" == "--tune-power" ]]; then
  [[ -n "${PRINTER_ADMIN_PIN:-}" ]] || {
    echo "Set PRINTER_ADMIN_PIN=<8-digit cartridge-door PIN> in $ENV_FILE first." >&2
    exit 2
  }
  echo "Updating HP DeskJet 4900 power settings on ${PRINTER_WIFI_IP}..."
  cdm_curl PATCH /cdm/power/v1/configuration \
    '{"sleepTimeout":5,"shutdownTimeoutInMinutes":240,"autoShutdownEnabled":"true","shutdownPrevention":"whenPortsAreActive"}'
  echo
  cdm_curl GET /cdm/power/v1/configuration
  echo
  exit 0
fi

if [[ "${1:-}" == "--align-printhead" ]]; then
  [[ -n "${PRINTER_ADMIN_PIN:-}" ]] || {
    echo "Set PRINTER_ADMIN_PIN=<8-digit cartridge-door PIN> in $ENV_FILE first." >&2
    exit 2
  }
  echo "Triggering HP DeskJet 4900 printhead alignment (penAlignSemiauto) on ${PRINTER_WIFI_IP}..."
  cdm_curl PATCH /cdm/calibration/v1/calibration/penAlignSemiauto '{"state":"pending"}'
  echo
  cdm_curl GET /cdm/calibration/v1/calibration/penAlignSemiauto
  echo
  exit 0
fi

auto_align_check() {
  local script_dir helper action
  script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
  helper="${script_dir}/auto-align-cartridge.py"
  [[ -f "$helper" && -n "${PRINTER_ADMIN_PIN:-}" ]] || return 0
  action=$(
    PRINTER_WIFI_IP="$PRINTER_WIFI_IP" \
    PRINTER_ADMIN_PIN="$PRINTER_ADMIN_PIN" \
    AUTO_ALIGN_ON_SWAP="${AUTO_ALIGN_ON_SWAP:-1}" \
    python3 "$helper" "$@" 2>/dev/null || true
  )
  case "$action" in
    alignment_triggered)
      echo "Detected new HP 47 cartridge(s); automatically triggered printhead alignment (penAlignSemiauto)."
      ;;
    baseline_recorded|pending_settle|printer_self_aligned|deferred_printer_alert)
      echo "Cartridge auto-align status: ${action}"
      ;;
  esac
}

if [[ "${1:-}" == "--check-cartridge-align" ]]; then
  shift
  auto_align_check "$@"
  exit 0
fi

if [[ "${1:-}" == "--watchdog" ]]; then
  # Only intervene if CUPS queue is stopped/disabled; never wake an idle sleeping printer.
  if lpstat -p HP_DeskJet_4900 2>/dev/null | grep -q "is idle"; then
    auto_align_check
    exit 0
  fi
  if lpstat -p HP_DeskJet_4900 2>/dev/null | grep -q "now printing"; then
    # Active print in progress; do not interrupt.
    exit 0
  fi
  echo "CUPS queue HP_DeskJet_4900 is not idle/printing; checking printer health..."
fi

if printer_lan_ready; then
  cupsenable HP_DeskJet_4900 2>/dev/null || true
  echo "Printer LAN IPP (${PRINTER_WIFI_IP}:631) is healthy."
  exit 0
fi

if ipp_usb_ready; then
  cupsenable HP_DeskJet_4900 2>/dev/null || true
  echo "Printer USB IPP (:60000) is healthy."
  exit 0
fi

echo "Printer IPP endpoints unresponsive; attempting USB reset ($USB_ID)..."
systemctl stop ipp-usb 2>/dev/null || true
if command -v usbreset >/dev/null 2>&1; then
  usbreset "$USB_ID" || true
fi
sleep 2
systemctl start ipp-usb 2>/dev/null || true

for _ in $(seq 1 5); do
  sleep 2
  if printer_lan_ready || ipp_usb_ready; then
    echo "Recovered via USB reset."
    cupsenable HP_DeskJet_4900 2>/dev/null || true
    exit 0
  fi
done

if [[ -n "${PRINTER_WIFI_IP:-}" && -n "${PRINTER_ADMIN_PIN:-}" ]]; then
  echo "Attempting HP CDM remote soft reboot via Wi-Fi ($PRINTER_WIFI_IP)..."
  cdm_curl PATCH /cdm/reset/v1/systemReset '{"state":"pending","resetLevel":"reboot"}' >/dev/null 2>&1 || true
  for _ in $(seq 1 15); do
    sleep 3
    if printer_lan_ready || ipp_usb_ready; then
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
    if printer_lan_ready || ipp_usb_ready; then
      echo "Recovered via smart-plug AC power cycle."
      cupsenable HP_DeskJet_4900 2>/dev/null || true
      exit 0
    fi
  done
fi

echo "Printer remains unresponsive; AC power cycle (~30s unplugged) is required." >&2
exit 1
