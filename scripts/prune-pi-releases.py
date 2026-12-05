"""Remove old printer deployment copies after their rollback window."""

import re
import shutil
import time
from pathlib import Path

ROOT = Path("/opt/hp-printer")
RELEASES = ROOT / "releases"
CONFIG = Path("/etc/hp-printer")
ROLLBACK_COPIES = 3
MIN_AGE_SECONDS = 14 * 24 * 3600


def main():
    current = (ROOT / "current").resolve(strict=True)
    if current.parent != RELEASES or not re.fullmatch(r"[0-9a-f]{40}", current.name):
        raise RuntimeError("Current printer release could not be identified")
    # Camera and service environment files can pin a runtime in an older release.
    pinned = {current}
    for file in CONFIG.glob("*.env"):
        for revision in re.findall(r"/opt/hp-printer/releases/([0-9a-f]{40})(?:/|\b)", file.read_text()):
            pinned.add(RELEASES / revision)
    deployments = [
        path for path in RELEASES.iterdir()
        if re.fullmatch(r"[0-9a-f]{40}", path.name) and not path.is_symlink() and path.is_dir()
    ]
    deployments.sort(key=lambda path: path.stat().st_mtime, reverse=True)
    cutoff = time.time() - MIN_AGE_SECONDS
    for path in deployments[ROLLBACK_COPIES:]:
        if path not in pinned and path.stat().st_mtime < cutoff:
            shutil.rmtree(path)
            print(f"Pruned old printer release {path.name}", flush=True)


if __name__ == "__main__":
    main()
