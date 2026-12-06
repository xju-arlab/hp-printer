"""Read-only, cached printer telemetry. Public output uses an attribute allowlist."""

import asyncio
import ipaddress
import json
import ssl
import struct
import time
from datetime import UTC, datetime
from urllib.parse import urlsplit

import httpx

from .config import PRINTER_NAME
from .ipp import MAX_ATTRIBUTES, Attribute, IPPError, parse, request

ATTRIBUTES = (
    b"printer-state", b"printer-state-reasons", b"printer-is-accepting-jobs",
    b"queued-job-count", b"marker-names", b"marker-levels", b"marker-types",
    b"marker-colors", b"marker-low-levels",
)
STATE = {3: "idle", 4: "processing", 5: "stopped"}
STATE_LABEL = {"idle": "空闲", "processing": "正在打印", "stopped": "已停止", "unknown": "暂不可读"}
INK_LABELS = {"tri-color ink": "彩色墨盒", "black ink": "黑色墨盒"}


def timestamp():
    return datetime.now(UTC).isoformat(timespec="seconds").replace("+00:00", "Z")


def decode(message):
    def texts(name):
        return [v.decode("utf-8", errors="replace")[:200] for v in message.values(name, 4)]

    def integers(name):
        return [struct.unpack("!i", v)[0] if len(v) == 4 else None for v in message.values(name, 4)]

    state = STATE.get(next(iter(integers(b"printer-state")), None), "unknown")
    reasons = list(dict.fromkeys(texts(b"printer-state-reasons")))[:32]
    normalized = {r.removesuffix("-error").removesuffix("-warning").removesuffix("-report") for r in reasons}
    paper_empty = "media-empty" in normalized if reasons else None
    paper_low = "media-low" in normalized if reasons else None
    levels, names = integers(b"marker-levels"), texts(b"marker-names")
    types, colors = texts(b"marker-types"), texts(b"marker-colors")
    thresholds = integers(b"marker-low-levels")
    supplies = []
    for i in range(min(max(len(names), len(levels)), 16)):
        raw_level = levels[i] if i < len(levels) else None
        level = raw_level if raw_level is not None and 0 <= raw_level <= 100 else None
        threshold = thresholds[i] if i < len(thresholds) else None
        original_name = names[i] if i < len(names) else f"耗材 {i + 1}"
        supplies.append({
            "name": INK_LABELS.get(original_name.lower(), original_name),
            "type": types[i] if i < len(types) else "unknown",
            "color": colors[i] if i < len(colors) else None,
            "levelPercent": level, "levelRaw": raw_level,
            "levelLabel": f"约 {level}%" if level is not None else "暂不可读",
            "low": level <= threshold if level is not None and threshold is not None else None,
            "lowThresholdPercent": threshold,
        })
    accepting = message.values(b"printer-is-accepting-jobs", 4)
    return {
        "reachable": True, "stale": False, "observedAt": timestamp(),
        "state": state, "stateLabel": STATE_LABEL[state], "reasons": reasons,
        "paperEmpty": paper_empty, "paperLow": paper_low,
        "paperLabel": "缺纸" if paper_empty else ("纸张不足" if paper_low else ("未报告缺纸" if reasons else "暂不可读")),
        "acceptingJobs": accepting[0] == b"\x01" if accepting else None,
        "queuedJobCount": next(iter(integers(b"queued-job-count")), None),
        "supplies": supplies,
    }


DEFAULT_DEVICE_URL = "http://127.0.0.1:60000/ipp/print"
MAX_CDM_BYTES = 64 * 1024


def _valid_pct(value):
    return value if isinstance(value, int) and not isinstance(value, bool) and 0 <= value <= 100 else None


def parse_cdm_supplies(payload: dict) -> dict[str, dict]:
    """Extract allowlisted exact ink percentages from HP CDM supplyAssessment JSON."""
    states = payload.get("supplyStates")
    if not isinstance(states, dict):
        return {}
    result: dict[str, dict] = {}
    black = states.get("K")
    if isinstance(black, dict):
        pct = _valid_pct(black.get("pctLevelRemaining"))
        if pct is not None:
            result["K"] = {"levelPercent": pct}
    color = states.get("CMY")
    if isinstance(color, dict):
        channels = {}
        for code, field in (("C", "percentLifeRemainingC"), ("M", "percentLifeRemainingM"), ("Y", "percentLifeRemainingY")):
            val = _valid_pct(color.get(field))
            if val is not None:
                channels[code] = val
        overall = _valid_pct(color.get("pctLevelRemaining"))
        candidates = [v for v in (overall, *channels.values()) if v is not None]
        if candidates:
            result["CMY"] = {"levelPercent": min(candidates), "channels": channels}
    return result


def apply_cdm_supplies(supplies: list[dict], cdm: dict[str, dict]) -> tuple[list[dict], bool]:
    """Merge exact CDM ink percentages into IPP supplies while keeping schema backward-compatible."""
    if not cdm or not supplies:
        return supplies, False
    updated = []
    applied = False
    for item in supplies:
        entry = dict(item)
        threshold = entry.get("lowThresholdPercent")
        low_limit = max(threshold if isinstance(threshold, int) else 10, 10)
        if entry.get("color") == "#000000" and "K" in cdm:
            pct = cdm["K"]["levelPercent"]
            entry.update({
                "levelPercent": pct,
                "levelRaw": pct,
                "levelLabel": "余量极低" if pct == 0 else f"{pct}%",
                "low": pct <= low_limit,
                "veryLow": pct <= 5,
            })
            applied = True
        elif entry.get("color") == "#00FFFF#FF00FF#FFFF00" and "CMY" in cdm:
            pct = cdm["CMY"]["levelPercent"]
            channels = cdm["CMY"].get("channels") or {}
            if all(ch in channels for ch in ("C", "M", "Y")):
                c, m, y = channels["C"], channels["M"], channels["Y"]
                if c == 0 and m == 0 and y == 0:
                    label = "余量极低"
                else:
                    label = f"青{c}% · 红{m}% · 黄{y}%"
            else:
                label = "余量极低" if pct == 0 else f"{pct}%"
            entry.update({
                "levelPercent": pct,
                "levelRaw": pct,
                "levelLabel": label,
                "low": pct <= low_limit,
                "veryLow": pct <= 5,
                "channels": channels or None,
            })
            applied = True
        updated.append(entry)
    return updated, applied


def parse_cdm_calibration(payload: dict) -> dict:
    """Detect whether the HP printer is waiting on semi-auto printhead alignment."""
    alerts = payload.get("alerts")
    if isinstance(alerts, list):
        for alert in alerts:
            if not isinstance(alert, dict):
                continue
            category = str(alert.get("category", "")).lower()
            if "calibration" in category or "penalign" in category:
                severity = str(alert.get("severity", "")).lower()
                stage = "scan_sheet" if severity in ("error", "warning", "") else "printing_sheet"
                return {
                    "needed": True,
                    "stage": stage,
                    "title": "新墨盒需要喷头对齐",
                    "subtitle": "取出刚打出的校准页，正面朝下放上扫描玻璃，按机身复印键即可完成",
                }
    return {"needed": False, "stage": "ready", "title": "", "subtitle": ""}


async def _fetch_cdm_json(cdm_client: httpx.AsyncClient, url: str) -> dict:
    try:
        async with cdm_client.stream("GET", url) as response:
            if response.status_code != 200:
                return {}
            raw = bytearray()
            async for chunk in response.aiter_bytes():
                raw.extend(chunk)
                if len(raw) > MAX_CDM_BYTES:
                    return {}
        parsed = json.loads(raw.decode("utf-8"))
        return parsed if isinstance(parsed, dict) else {}
    except (httpx.HTTPError, ValueError, OSError):
        return {}


async def fetch_lan_cdm(host: str) -> dict:
    """Read exact ink assessment and calibration alerts from the private LAN HP printer's CDM."""
    try:
        addr = ipaddress.ip_address(host)
    except ValueError:
        return {}
    if not addr.is_private or addr.is_loopback:
        return {}
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        async with httpx.AsyncClient(verify=ctx, trust_env=False, timeout=2.5) as cdm_client:
            assessment, alerts = await asyncio.gather(
                _fetch_cdm_json(cdm_client, f"https://{host}/cdm/supply/v1/supplyAssessment"),
                _fetch_cdm_json(cdm_client, f"https://{host}/cdm/alert/v1/alerts"),
            )
        supplies = parse_cdm_supplies(assessment)
        calibration = parse_cdm_calibration(alerts)
        return {"supplies": supplies, "calibration": calibration}
    except (httpx.HTTPError, ValueError, OSError):
        return {}


async def fetch_lan_cdm_supplies(host: str) -> dict[str, dict]:
    """Read exact ink assessment from the private LAN HP printer's self-signed HTTPS CDM."""
    return (await fetch_lan_cdm(host)).get("supplies", {})


class PrinterStatus:
    def __init__(self, cups_url, device_url=DEFAULT_DEVICE_URL, *, cdm_fetcher=None):
        self.cups_url = cups_url
        self.device_url = device_url
        self._cdm_fetcher = cdm_fetcher or fetch_lan_cdm
        self.lock = asyncio.Lock()
        self.checked_at = 0.0
        self.cached = None
        self.previous = {}
        self._active_uploads = 0

    @property
    def _single_usb_channel(self) -> bool:
        return self.device_url == DEFAULT_DEVICE_URL

    def begin_upload(self):
        self._active_uploads += 1

    def end_upload(self):
        self._active_uploads = max(0, self._active_uploads - 1)

    def last_reading(self, name):
        return self.previous.get(name, {
            "observedAt": None, "state": "unknown", "stateLabel": "暂不可读", "reasons": [],
            "paperEmpty": None, "paperLow": None, "paperLabel": "暂不可读",
            "acceptingJobs": None, "queuedJobCount": None, "supplies": [],
        })

    async def read_source(self, client, name, url):
        message = request(uri=url.replace("http://", "ipp://", 1))
        message.replace(b"requested-attributes", 0x44, ATTRIBUTES[0])
        message.groups[0].attributes.extend(Attribute(0x44, b"", item) for item in ATTRIBUTES[1:])
        try:
            async with client.stream("POST", url, content=message.encode(),
                                     headers={"Content-Type": "application/ipp"}, timeout=4) as response:
                response.raise_for_status()
                content = bytearray()
                async for chunk in response.aiter_bytes():
                    content.extend(chunk)
                    if len(content) > MAX_ATTRIBUTES:
                        raise IPPError("Excessive status response")
            parsed = parse(bytes(content), allow_document=False)
            if parsed.code >= 0x0400:
                raise IPPError("Status unavailable")
            result = decode(parsed)
            self.previous[name] = result
            return result
        except (httpx.HTTPError, IPPError, ValueError):
            # Keep the last readings with explicit age/stale flags, never fake 0% ink.
            return {**self.last_reading(name), "reachable": False, "stale": True, "error": "unreachable"}

    async def get(self, client):
        async with self.lock:
            if self.cached is not None and time.monotonic() - self.checked_at < 15:
                return self.cached
            queue = await self.read_source(client, "queue", self.cups_url)
            printing = (
                self._active_uploads > 0
                or (queue["reachable"] and (queue["state"] == "processing" or (queue.get("queuedJobCount") or 0) > 0))
            )
            if printing and self._single_usb_channel:
                # Single-interface IPP-over-USB: give CUPS exclusive use while printing.
                device = {**self.last_reading("device"), "reachable": False,
                          "stale": True, "deferred": True}
                cdm_raw: dict = {}
            elif not self._single_usb_channel:
                host = urlsplit(self.device_url).hostname or ""
                device, cdm_raw = await asyncio.gather(
                    self.read_source(client, "device", self.device_url),
                    self._cdm_fetcher(host),
                )
                if not device["reachable"] and not printing:
                    # Fall back to USB ipp-usb if the LAN Wi-Fi address is temporarily offline.
                    device = await self.read_source(client, "device", DEFAULT_DEVICE_URL)
            else:
                device = await self.read_source(client, "device", self.device_url)
                cdm_raw = {}

            if isinstance(cdm_raw, dict) and ("supplies" in cdm_raw or "calibration" in cdm_raw):
                cdm_supplies = cdm_raw.get("supplies") or {}
                calibration = cdm_raw.get("calibration") or {"needed": False, "stage": "ready", "title": "", "subtitle": ""}
            else:
                cdm_supplies = cdm_raw if isinstance(cdm_raw, dict) else {}
                calibration = {"needed": False, "stage": "ready", "title": "", "subtitle": ""}

            supplies, exact_supplies = apply_cdm_supplies(device["supplies"], cdm_supplies)
            if exact_supplies:
                device = {**device, "supplies": supplies}
                self.previous["device"] = device

            reported = queue if (printing and (self._single_usb_channel or not device["reachable"])) else device
            self.cached = {
                "schemaVersion": 1, "printerName": PRINTER_NAME, "model": "HP DeskJet 4900 series",
                "checkedAt": timestamp(), "observedAt": device["observedAt"], "refreshAfterSeconds": 15,
                "online": reported["reachable"], "stale": reported["stale"],
                "state": reported["state"] if reported["reachable"] else "unknown",
                "stateLabel": reported["stateLabel"] if reported["reachable"] else "暂时无法读取设备",
                "paperEmpty": reported["paperEmpty"] if reported["reachable"] else None,
                "paperLow": reported["paperLow"] if reported["reachable"] else None,
                "paperLabel": reported["paperLabel"] if reported["reachable"] else "暂不可读",
                "supplies": supplies, "suppliesApproximate": not exact_supplies,
                "suppliesStale": device["stale"],
                "calibration": calibration,
                "source": "queue" if reported is queue else "device", "device": device, "queue": queue,
                "paperReportsDiffer": (
                    device["paperEmpty"] != queue["paperEmpty"]
                    if device["reachable"] and queue["reachable"]
                    and device["paperEmpty"] is not None and queue["paperEmpty"] is not None else None
                ),
            }
            self.checked_at = time.monotonic()
            return self.cached
