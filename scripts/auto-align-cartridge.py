#!/usr/bin/env python3
"""Automatic post-cartridge-swap printhead alignment for HP DeskJet 4900 via local LAN CDM.

Runs safely from hp-printer-watchdog.timer (every 2 minutes):
- Reads /cdm/supply/v1/supplyAssessment over private LAN HTTPS (does not wake sleeping printer).
- Fingerprints the installed K + CMY cartridge pair via SHA-256 of their consumableUniqueId values.
- On first run (baseline), records the current cartridge pair without triggering alignment.
- When a new cartridge pair is detected, waits for a short settle window (default 90s) so both
  black and color cartridges can be swapped together, verifies carriage/setup/calibration are idle
  and paper is loaded, then triggers penAlignSemiauto once per cartridge swap.
"""

from __future__ import annotations

import base64
import hashlib
import ipaddress
import json
import os
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Callable

DEFAULT_STATE_PATH = Path("/var/lib/hp-printer/cartridge-align-state.json")
DEFAULT_SETTLE_SECONDS = 90
MAX_RESPONSE_BYTES = 64 * 1024


def cartridge_fingerprint(assessment: dict[str, Any]) -> str | None:
    """Return a stable SHA-256 fingerprint for the installed K + CMY pair, or None if incomplete."""
    states = assessment.get("supplyStates")
    if not isinstance(states, dict):
        return None
    parts: list[str] = []
    for slot in ("K", "CMY"):
        entry = states.get(slot)
        if not isinstance(entry, dict):
            return None
        uid = entry.get("consumableUniqueId")
        if not isinstance(uid, str) or not uid.strip():
            return None
        parts.append(f"{slot}:{uid.strip()}")
    return hashlib.sha256("|".join(parts).encode("utf-8")).hexdigest()


def is_private_lan_ip(host: str) -> bool:
    try:
        addr = ipaddress.ip_address(host)
    except ValueError:
        return False
    return addr.is_private and not addr.is_loopback


def make_cdm_client(ip: str, pin: str) -> Callable[[str, str, dict[str, Any] | None], dict[str, Any] | None]:
    if not is_private_lan_ip(ip):
        raise ValueError(f"Refusing non-private printer IP: {ip!r}")
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    auth = base64.b64encode(f"admin:{pin}".encode("utf-8")).decode("ascii")

    def call(method: str, path: str, body: dict[str, Any] | None = None) -> dict[str, Any] | None:
        headers = {"Authorization": f"Basic {auth}"}
        data: bytes | None = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(f"https://{ip}{path}", data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, context=ctx, timeout=5) as resp:
                raw = resp.read(MAX_RESPONSE_BYTES + 1)
                if len(raw) > MAX_RESPONSE_BYTES:
                    return None
                if not raw.strip():
                    return {}
                parsed = json.loads(raw.decode("utf-8"))
                return parsed if isinstance(parsed, dict) else {}
        except (urllib.error.URLError, TimeoutError, ValueError, OSError):
            return None

    return call


def cups_queue_is_idle(queue: str) -> bool:
    try:
        proc = subprocess.run(
            ["lpstat", "-p", queue],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return False
    return proc.returncode == 0 and "is idle" in proc.stdout


def load_state(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_state(path: Path, state: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o750)
    tmp = path.with_suffix(".tmp")
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(state, handle, indent=2, sort_keys=True)
            handle.write("\n")
        os.replace(tmp, path)
    except Exception:
        tmp.unlink(missing_ok=True)
        raise


def has_blocking_alert(alerts: dict[str, Any] | None) -> bool:
    if not isinstance(alerts, dict):
        return False
    items = alerts.get("alerts")
    if not isinstance(items, list):
        return False
    blocking = ("outofmedia", "mediaempty", "dooropen", "coveropen", "jam", "cartridgemissing", "penmissing")
    for item in items:
        text = json.dumps(item).lower()
        if any(token in text for token in blocking):
            return True
    return False


def evaluate_and_align(
    cdm_call: Callable[[str, str, dict[str, Any] | None], dict[str, Any] | None],
    state: dict[str, Any],
    *,
    now: float,
    queue_idle: bool,
    settle_seconds: int = DEFAULT_SETTLE_SECONDS,
    baseline_only: bool = False,
) -> tuple[str, dict[str, Any]]:
    """Evaluate cartridge state and trigger penAlignSemiauto once per verified cartridge swap."""
    assessment = cdm_call("GET", "/cdm/supply/v1/supplyAssessment", None)
    if not assessment:
        return "unreachable", state

    fp = cartridge_fingerprint(assessment)
    if fp is None:
        # Cartridge door may be open or one cartridge temporarily removed mid-swap.
        return "incomplete_cartridges", state

    aligned_fp = state.get("aligned_fingerprint")
    if not aligned_fp:
        new_state = {
            "aligned_fingerprint": fp,
            "aligned_at": int(now),
            "baseline_initialized": True,
        }
        return "baseline_recorded", new_state

    if fp == aligned_fp:
        if "pending_fingerprint" in state:
            cleaned = {
                "aligned_fingerprint": aligned_fp,
                "aligned_at": state.get("aligned_at", int(now)),
            }
            return "unchanged", cleaned
        return "unchanged", state

    if baseline_only:
        return "baseline_preserved", state

    # New cartridge pair detected; wait for settle window so dual-cartridge swaps complete first.
    pending_fp = state.get("pending_fingerprint")
    pending_since = state.get("pending_since")
    if pending_fp != fp or not isinstance(pending_since, (int, float)):
        updated = {
            "aligned_fingerprint": aligned_fp,
            "aligned_at": state.get("aligned_at"),
            "pending_fingerprint": fp,
            "pending_since": int(now),
            "printer_self_aligning": False,
        }
        return "pending_settle", updated

    # Check if printer is already running calibration on its own.
    calib = cdm_call("GET", "/cdm/calibration/v1/calibration/penAlignSemiauto", None)
    if not calib:
        return "calibration_unreachable", state

    calib_state = str(calib.get("state", "")).lower()
    if calib_state != "idle":
        updated = {**state, "printer_self_aligning": True}
        return "printer_already_aligning", updated

    if state.get("printer_self_aligning") and str(calib.get("lastResult", "")).lower() == "success":
        completed = {
            "aligned_fingerprint": fp,
            "aligned_at": int(now),
            "trigger": "printer_self",
        }
        return "printer_self_aligned", completed

    if now - pending_since < settle_seconds:
        return "waiting_settle", state

    if not queue_idle:
        return "deferred_busy_queue", state

    setup = cdm_call("GET", "/cdm/print/v2/setupStatus", None)
    if not setup or str(setup.get("carriageStatus", "")).lower() != "ok":
        return "deferred_carriage_not_ready", state

    cart_setup = cdm_call("GET", "/cdm/supply/v1/cartridgeSetup", None)
    if cart_setup and str(cart_setup.get("state", "")).lower() != "idle":
        return "deferred_cartridge_setup", state

    alerts = cdm_call("GET", "/cdm/alert/v1/alerts", None)
    if has_blocking_alert(alerts):
        return "deferred_printer_alert", state

    res = cdm_call("PATCH", "/cdm/calibration/v1/calibration/penAlignSemiauto", {"state": "pending"})
    if res is None:
        return "trigger_failed", state

    done_state = {
        "aligned_fingerprint": fp,
        "aligned_at": int(now),
        "trigger": "auto_watchdog",
    }
    return "alignment_triggered", done_state


def main(argv: list[str]) -> int:
    baseline_only = "--init-baseline" in argv[1:]
    if os.environ.get("AUTO_ALIGN_ON_SWAP", "1") == "0":
        print("disabled")
        return 0

    ip = os.environ.get("PRINTER_WIFI_IP", "192.168.5.250").strip()
    pin = os.environ.get("PRINTER_ADMIN_PIN", "").strip()
    queue = os.environ.get("HP_PRINTER_QUEUE", "HP_DeskJet_4900").strip()
    state_path = Path(os.environ.get("HP_CARTRIDGE_STATE_FILE", str(DEFAULT_STATE_PATH)))
    settle_seconds = int(os.environ.get("AUTO_ALIGN_SETTLE_SECONDS", str(DEFAULT_SETTLE_SECONDS)))

    if not pin:
        print("skipped_no_pin")
        return 0

    cdm_call = make_cdm_client(ip, pin)
    old_state = load_state(state_path)
    action, new_state = evaluate_and_align(
        cdm_call,
        old_state,
        now=time.time(),
        queue_idle=True if baseline_only else cups_queue_is_idle(queue),
        settle_seconds=settle_seconds,
        baseline_only=baseline_only,
    )
    if new_state != old_state:
        save_state(state_path, new_state)
    print(action)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
