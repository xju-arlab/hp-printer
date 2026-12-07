"""Parallel Pi-side PDF -> PCL3GUI2 pre-rasterizer for zero-gap queued print jobs.

When a second print job arrives while CUPS is actively printing the first job, stock CUPS
leaves the queued PDF untouched until the first job's socket backend exits. This module runs
the exact same CUPS filter pipeline (pdftopdf | gstoraster | hpcups) on spare Raspberry Pi 4B
CPU cores right when the queued PDF arrives, producing ready-to-stream PCL3GUI2 bytes
(application/vnd.cups-raw) so CUPS can blast Job N+1 to the printer immediately after Job N.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import os
import struct
import subprocess
import tempfile
import threading
import time
from pathlib import Path

from .ipp import Message

log = logging.getLogger("uvicorn.error.hp_printer.preraster")

FILTER_DIR = Path("/usr/lib/cups/filter")
DEFAULT_PPD_COPY = Path("/var/lib/hp-printer/HP_DeskJet_4900.ppd")
MAX_PCL_BYTES = 128 * 1024 * 1024
PRERASTER_TIMEOUT_SECONDS = 45.0

MEDIA_TO_PPD = {
    "iso_a4_210x297mm": "A4",
    "na_letter_8.5x11in": "Letter",
    "na_legal_8.5x14in": "Legal",
    "iso_a5_148x210mm": "A5",
    "iso_a6_105x148mm": "A6",
    "jis_b5_182x257mm": "B5",
    "na_index-4x6_4x6in": "Card4x6",
    "na_5x7_5x7in": "Photo2L",
}

QUALITY_TO_PPD = {
    3: "Draft",
    4: "Normal",
    5: "High",
}

ORIENTATION_TO_PPD = {
    3: "3",
    4: "4",
    5: "5",
    6: "6",
}


def extract_job_options(message: Message) -> dict[str, object]:
    """Extract safe IPP job-template attributes used to drive pdftopdf|gstoraster|hpcups."""
    opts: dict[str, object] = {}

    def first_int(name: bytes) -> int | None:
        vals = message.values(name, 2) or message.values(name, 1)
        if vals and len(vals[0]) == 4:
            return struct.unpack("!i", vals[0])[0]
        return None

    def first_str(name: bytes) -> str | None:
        vals = message.values(name, 2) or message.values(name, 1)
        if vals:
            try:
                return vals[0].decode("utf-8").strip()
            except UnicodeError:
                return None
        return None

    quality = first_int(b"print-quality")
    if quality in QUALITY_TO_PPD:
        opts["cupsPrintQuality"] = QUALITY_TO_PPD[quality]

    color = first_str(b"print-color-mode")
    if color == "monochrome":
        opts["ColorModel"] = "KGray"
    elif color in ("color", "auto"):
        opts["ColorModel"] = "RGB"

    media = first_str(b"media")
    if media:
        mapped = MEDIA_TO_PPD.get(media.lower())
        if mapped:
            opts["PageSize"] = mapped
        else:
            opts["_unsupported"] = f"media={media}"
    elif message.values(b"media-col", 2):
        x_dim = first_int(b"x-dimension")
        y_dim = first_int(b"y-dimension")
        if x_dim and y_dim and abs(x_dim - 21000) <= 250 and abs(y_dim - 29700) <= 250:
            opts["PageSize"] = "A4"
        elif x_dim and y_dim and abs(x_dim - 21590) <= 250 and abs(y_dim - 27940) <= 250:
            opts["PageSize"] = "Letter"
        else:
            opts["_unsupported"] = "media-col"

    # Bail out to native CUPS if page-ranges or real finishings (anything other than 3=none) are set.
    for complex_attr in (b"page-ranges", b"finishings-col"):
        if message.values(complex_attr, 2):
            opts["_unsupported"] = complex_attr.decode("ascii")
    finishings = message.values(b"finishings", 2)
    if finishings:
        for raw in finishings:
            if len(raw) != 4 or struct.unpack("!i", raw)[0] != 3:
                opts["_unsupported"] = "finishings"
                break

    sides = first_str(b"sides")
    if sides and sides != "one-sided":
        opts["_unsupported"] = f"sides={sides}"

    # The pipeline renders one copy. The job is then submitted as raw, and the CUPS backend
    # resends the whole file once per copy. That gives collated copies only.
    copies = first_int(b"copies")
    if copies is not None and not 1 <= copies <= 50:
        opts["_unsupported"] = f"copies={copies}"
    elif (copies or 1) > 1 and first_str(b"multiple-document-handling") == "separate-documents-uncollated-copies":
        opts["_unsupported"] = "uncollated-copies"

    orient = first_int(b"orientation-requested")
    if orient in ORIENTATION_TO_PPD:
        opts["orientation-requested"] = ORIENTATION_TO_PPD[orient]

    nup = first_int(b"number-up")
    if nup is not None and nup != 1:
        if nup in (2, 4, 6, 9, 16):
            opts["number-up"] = str(nup)
        else:
            opts["_unsupported"] = f"number-up={nup}"

    scaling = first_str(b"print-scaling")
    if scaling in ("fit", "fill", "none", "auto", "auto-fit"):
        opts["print-scaling"] = scaling

    return opts


def build_filter_option_string(opts: dict[str, object]) -> str | None:
    """Return the CUPS options string, or None if the job should fall back to native CUPS."""
    if opts.get("_unsupported"):
        return None
    parts = [
        f"PageSize={opts.get('PageSize', 'A4')}",
        f"ColorModel={opts.get('ColorModel', 'RGB')}",
        f"cupsPrintQuality={opts.get('cupsPrintQuality', 'Normal')}",
    ]
    for key in ("orientation-requested", "number-up", "print-scaling"):
        val = opts.get(key)
        if isinstance(val, str) and val:
            parts.append(f"{key}={val}")
    return " ".join(parts)


class PreRasterizer:
    """Bounded async worker pool that compiles queued PDFs into PCL3GUI2 on Pi 4B."""

    def __init__(self, ppd_path: Path = DEFAULT_PPD_COPY, *, max_workers: int = 2):
        self.ppd_path = ppd_path
        self._sem = asyncio.Semaphore(max_workers)
        self._job_opts: dict[int, dict[str, object]] = {}

    def available(self) -> bool:
        return (
            self.ppd_path.is_file()
            and os.access(self.ppd_path, os.R_OK)
            and all((FILTER_DIR / name).is_file() for name in ("pdftopdf", "gstoraster", "hpcups"))
        )

    def remember_job(self, job_id: int, message: Message) -> None:
        self._job_opts[job_id] = extract_job_options(message)
        if len(self._job_opts) > 256:
            oldest = next(iter(self._job_opts))
            self._job_opts.pop(oldest, None)

    def pop_job_options(self, job_id: int | None, message: Message) -> dict[str, object]:
        base = dict(self._job_opts.pop(job_id, {})) if job_id else {}
        base.update(extract_job_options(message))
        return base

    async def render_pdf(self, pdf_bytes: bytes, opts: dict[str, object], *, job_id: int = 0) -> bytes | None:
        """Render PDF bytes to PCL3GUI2 bytes, returning None on any unsupported case or error."""
        if not self.available() or not pdf_bytes.startswith(b"%PDF-"):
            return None
        opt_str = build_filter_option_string(opts)
        if opt_str is None:
            return None

        async with self._sem:
            started = time.perf_counter()
            tmp_path: str | None = None
            try:
                with tempfile.NamedTemporaryFile(prefix="hp-preraster-", suffix=".pdf", delete=False) as tmp:
                    tmp.write(pdf_bytes)
                    tmp_path = tmp.name

                env = {
                    **os.environ,
                    "PPD": str(self.ppd_path),
                    "CHARSET": "utf-8",
                    "CONTENT_TYPE": "application/pdf",
                    "FINAL_CONTENT_TYPE": "printer/HP_DeskJet_4900",
                }
                job_str = str(job_id or 1)
                timeout = PRERASTER_TIMEOUT_SECONDS

                def _run_pipeline() -> bytes | None:
                    # The thread owns the deadline: an asyncio timeout cannot stop a worker
                    # thread, so Ghostscript would keep running after its semaphore slot is freed.
                    lock = threading.Lock()
                    expired = threading.Event()
                    procs: list[subprocess.Popen] = []

                    def kill_all():
                        with lock:
                            for proc in procs:
                                with contextlib.suppress(OSError):
                                    proc.kill()

                    def on_deadline():
                        expired.set()
                        kill_all()

                    def spawn(name, stdin, *source):
                        with lock:
                            if expired.is_set():
                                raise TimeoutError("Pre-rasterization deadline passed")
                            # One copy only: CUPS repeats raw files once per requested copy.
                            proc = subprocess.Popen(
                                [str(FILTER_DIR / name), job_str, "hp-printer", "job", "1", opt_str, *source],
                                stdin=stdin, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env,
                            )
                            procs.append(proc)
                            return proc

                    timer = threading.Timer(timeout, on_deadline)
                    timer.daemon = True
                    timer.start()
                    out = bytearray()
                    try:
                        p0 = spawn("pdftopdf", subprocess.DEVNULL, tmp_path)
                        p1 = spawn("gstoraster", p0.stdout)
                        p0.stdout.close()
                        p2 = spawn("hpcups", p1.stdout)
                        p1.stdout.close()
                        while chunk := p2.stdout.read(65536):
                            out.extend(chunk)
                            if len(out) > MAX_PCL_BYTES:
                                kill_all()
                                return None
                    except BaseException:
                        kill_all()
                        raise
                    finally:
                        timer.cancel()
                        for proc in procs:
                            proc.wait()
                            if proc.stdout:
                                proc.stdout.close()
                    if expired.is_set() or any(proc.returncode != 0 for proc in procs) or len(out) < 64:
                        return None
                    return bytes(out)

                pcl = await asyncio.to_thread(_run_pipeline)
                if pcl is not None:
                    log.info(
                        "Pre-rasterized job=%s pdf=%dKB -> pcl=%dKB in %.0f ms (%s)",
                        job_id, len(pdf_bytes) // 1024, len(pcl) // 1024,
                        (time.perf_counter() - started) * 1000, opt_str,
                    )
                return pcl
            except (TimeoutError, OSError, ValueError):
                return None
            finally:
                if tmp_path:
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass
