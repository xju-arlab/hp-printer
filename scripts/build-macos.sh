#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="$(uname -m)"
case "$ARCH" in
  arm64|x86_64) ;;
  *) echo "Unsupported macOS architecture: $ARCH" >&2; exit 1 ;;
esac
WORK="$(mktemp -d "${TMPDIR:-/tmp}/hp-printer-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/ICTHub Printer.app"
ICONSET="$WORK/AppIcon.iconset"
STAGE="$WORK/dmg"
OUT="$ROOT/dist/ICTHubPrinter-macos-$ARCH.dmg"

cd "$ROOT"
# A python.org framework interpreter (preinstalled on GitHub's macOS runners) bakes an OpenSSL
# directory that users' Macs lack, so v1.0.4 could not verify sign-in. Build with uv's Python.
export UV_PYTHON_PREFERENCE=only-managed
(cd "$ROOT/macos/campus-relay" && CGO_ENABLED=0 go build -trimpath -o "$WORK/ICTHubCampusRelay" .)
uv sync --locked --python 3.12 --group build
uv run --locked --python 3.12 pyinstaller --noconfirm --clean --onefile \
  --name ICTHubPrinterBackend --paths src \
  --add-binary "$WORK/ICTHubCampusRelay:." \
  --add-data "$ROOT/src/hp_printer/printer-lan-ca.pem:hp_printer" \
  --collect-submodules uvicorn --collect-submodules hp_printer \
  --distpath "$WORK/backend" --workpath "$WORK/pyinstaller" \
  --specpath "$WORK" src/hp_printer/macos_entry.py
# Sign-in has to verify TLS on a Mac with none of the build machine's certificate paths.
SSL_CERT_FILE=/nonexistent SSL_CERT_DIR=/nonexistent "$WORK/backend/ICTHubPrinterBackend" --self-test

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ICONSET" "$STAGE" "$ROOT/dist"
cp "$ROOT/macos/Info.plist" "$APP/Contents/Info.plist"
(
  cd "$ROOT/macos/campus-relay"
  license_dir="$APP/Contents/Resources/CampusRelayLicenses"
  while IFS=$'\t' read -r module directory; do
    [ -n "$directory" ] || continue
    for license in "$directory/LICENSE" "$directory/COPYING" "$directory/NOTICE" "$directory/PATENTS"; do
      [ -f "$license" ] || continue
      mkdir -p "$license_dir/$module"
      cp "$license" "$license_dir/$module/"
    done
  done < <(go list -m -f '{{if not .Main}}{{.Path}}{{"\t"}}{{.Dir}}{{end}}' all)
)
cp "$WORK/backend/ICTHubPrinterBackend" "$APP/Contents/MacOS/ICTHubPrinterBackend"
swiftc -parse-as-library -swift-version 5 -O -target "$ARCH-apple-macosx13.0" \
  -framework AppKit -framework SwiftUI \
  "$ROOT/macos/ICTHubPrinterMac.swift" "$ROOT/macos/MonitorAppearance.swift" -o "$APP/Contents/MacOS/ICTHubPrinterMac"
swiftc -parse-as-library -swift-version 5 -O -target "$ARCH-apple-macosx13.0" \
  -I "$ROOT/macos/CUPS" -framework AppKit -framework SwiftUI \
  "$ROOT/macos/PrintMonitor.swift" "$ROOT/macos/PrintMonitorCamera.swift" \
  "$ROOT/macos/PrintMonitorView.swift" "$ROOT/macos/PaperEmptyAlert.swift" "$ROOT/macos/AlignmentGuideView.swift" \
  "$ROOT/macos/MonitorAppearance.swift" -o "$APP/Contents/MacOS/ICTHubPrintMonitor"

for entry in '16 16x16' '32 16x16@2x' '32 32x32' '64 32x32@2x' \
             '128 128x128' '256 128x128@2x' '256 256x256' '512 256x256@2x' \
             '512 512x512' '1024 512x512@2x'; do
  size="${entry%% *}"
  name="${entry#* }"
  sips -s format png -z "$size" "$size" \
    "$ROOT/windows/ICTHubPrinter.Setup/Assets/printer.png" --out "$ICONSET/icon_$name.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign - "$APP"

cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/macos/README.txt" "$STAGE/README.txt"
rm -f "$OUT"
hdiutil create -volname "ICTHub Printer" -srcfolder "$STAGE" -format UDZO -ov "$OUT" >/dev/null
hdiutil verify "$OUT" >/dev/null
(cd "$ROOT/dist" && shasum -a 256 "${OUT##*/}" > SHA256SUMS-macos.txt)
printf 'Built %s\n' "$OUT"
