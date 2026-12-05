#!/usr/bin/env bash
set -Eeuo pipefail

# One-command deployment from a developer machine to the Raspberry Pi via SSH.
# Syncs the committed local branch over git bundle (no GitHub credentials needed on Pi)
# and runs sudo scripts/install-pi.sh (gateway + camera + hpcups PCL3GUI2 + cleanup + watchdog).
#
# Usage:
#   ./scripts/deploy-pi.sh                # deploys current branch to ssh alias "pi4"
#   HP_PRINTER_SSH_TARGET=winbeau@192.168.5.200 ./scripts/deploy-pi.sh

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
TARGET="${HP_PRINTER_SSH_TARGET:-pi4}"
REMOTE_REPO="${HP_PRINTER_REMOTE_REPO:-/home/winbeau/xju-arlab/hp-printer}"
BRANCH=$(git -C "$REPO" rev-parse --abbrev-ref HEAD)

if [[ -n $(git -C "$REPO" status --porcelain) ]]; then
  echo "Commit local changes before deploying to $TARGET." >&2
  exit 1
fi

BUNDLE=$(mktemp "${TMPDIR:-/tmp}/hp-printer-deploy.XXXXXX.bundle")
trap 'rm -f "$BUNDLE"' EXIT

echo "Packing $BRANCH ($(git -C "$REPO" rev-parse --short HEAD)) for $TARGET..."
git -C "$REPO" bundle create "$BUNDLE" "$BRANCH" >/dev/null
scp -q "$BUNDLE" "${TARGET}:/tmp/hp-printer-deploy.bundle"

ssh -t "$TARGET" "set -euo pipefail
mkdir -p \"\$(dirname '$REMOTE_REPO')\"
if [[ ! -d '$REMOTE_REPO/.git' ]]; then
  git clone /tmp/hp-printer-deploy.bundle '$REMOTE_REPO'
fi
cd '$REMOTE_REPO'
git fetch /tmp/hp-printer-deploy.bundle '$BRANCH':refs/remotes/localbundle/'$BRANCH'
git checkout -B '$BRANCH' refs/remotes/localbundle/'$BRANCH'
rm -f /tmp/hp-printer-deploy.bundle
sudo bash '$REMOTE_REPO/scripts/install-pi.sh'
systemctl is-active hp-printer.service hp-printer-camera.service cups.service hp-printer-watchdog.timer
"
