import asyncio
import os
import struct
import time

import httpx
import pytest
from fastapi.testclient import TestClient

from hp_printer import preraster
from hp_printer.auth import owner_key
from hp_printer.config import GatewayConfig
from hp_printer.gateway import create_app
from hp_printer.ipp import Attribute, Group, parse, request
from hp_printer.preraster import PreRasterizer, build_filter_option_string, extract_job_options


def test_extract_job_options_maps_quality_color_and_media():
    msg = request(0x0005)
    msg.groups.append(Group(2, [
        Attribute(0x23, b"print-quality", struct.pack("!i", 5)),
        Attribute(0x44, b"print-color-mode", b"monochrome"),
        Attribute(0x44, b"media", b"iso_a4_210x297mm"),
        Attribute(0x21, b"copies", struct.pack("!i", 2)),
        Attribute(0x23, b"finishings", struct.pack("!i", 3)),
    ]))
    opts = extract_job_options(msg)
    assert build_filter_option_string(opts) == "PageSize=A4 ColorModel=KGray cupsPrintQuality=High"


def test_extract_job_options_accepts_standard_a4_media_col():
    msg = request(0x0005)
    msg.groups.append(Group(2, [
        Attribute(0x34, b"media-col", b""),
        Attribute(0x21, b"x-dimension", struct.pack("!i", 21000)),
        Attribute(0x21, b"y-dimension", struct.pack("!i", 29700)),
        Attribute(0x37, b"", b""),
        Attribute(0x23, b"print-quality", struct.pack("!i", 3)),
        Attribute(0x44, b"print-color-mode", b"color"),
    ]))
    opts = extract_job_options(msg)
    assert build_filter_option_string(opts) == "PageSize=A4 ColorModel=RGB cupsPrintQuality=Draft"


def test_extract_job_options_bails_on_unsupported_page_ranges():
    msg = request(0x0005)
    msg.groups.append(Group(2, [
        Attribute(0x33, b"page-ranges", struct.pack("!ii", 1, 2)),
    ]))
    opts = extract_job_options(msg)
    assert build_filter_option_string(opts) is None


def test_gateway_prerasterizes_queued_pdf_when_cups_busy_and_serves_my_jobs(tmp_path, monkeypatch):
    claims = {"iss": "https://auth.icthub.top/application/o/hp-printer/", "sub": "u-1", "email": "u@xju.edu.cn", "email_verified": True, "groups": ["hp-printer-users"]}
    owner = owner_key(claims).encode()
    seen_formats = []
    cancelled_ids = []
    cups_busy = True

    monkeypatch.setattr(PreRasterizer, "available", lambda self: True)

    async def fake_render(self, pdf_bytes, opts, *, job_id=0):
        assert pdf_bytes.startswith(b"%PDF-")
        assert opts.get("ColorModel") == "RGB"
        return b"\x1bE\x1b%-12345X@PJL FAKE PCL3GUI2 DATA" + b"0" * 64

    monkeypatch.setattr(PreRasterizer, "render_pdf", fake_render)

    def handle_cups(req: httpx.Request) -> httpx.Response:
        msg = parse(req.content)
        reply = request()
        reply.code = 0
        reply.request_id = msg.request_id
        if msg.code == 0x000B:  # Get-Printer-Attributes (busy check)
            reply.groups.append(Group(4, [
                Attribute(0x23, b"printer-state", struct.pack("!i", 4 if cups_busy else 3)),
                Attribute(0x21, b"queued-job-count", struct.pack("!i", 1 if cups_busy else 0)),
            ]))
        elif msg.code == 0x0002:  # Print-Job
            seen_formats.append((msg.values(b"document-format", 1), msg.document[:8]))
            reply.groups.append(Group(2, [Attribute(0x21, b"job-id", struct.pack("!i", 77))]))
        elif msg.code == 0x000A:  # Get-Jobs
            reply.groups.append(Group(2, [
                Attribute(0x21, b"job-id", struct.pack("!i", 77)),
                Attribute(0x42, b"job-name", b"Paper.pdf"),
                Attribute(0x23, b"job-state", struct.pack("!i", 3)),
                Attribute(0x42, b"job-originating-user-name", owner),
                Attribute(0x21, b"time-at-creation", struct.pack("!i", 1796519500)),
                Attribute(0x21, b"time-at-completed", struct.pack("!i", 0)),
            ]))
        elif msg.code == 0x0009:  # Get-Job-Attributes (ownership check)
            reply.groups.append(Group(2, [Attribute(0x42, b"job-originating-user-name", owner)]))
        elif msg.code == 0x0008:  # Cancel-Job
            cancelled_ids.append(msg.job_id())
        return httpx.Response(200, content=reply.encode())

    class FakeVerifier:
        def verify(self, token):
            return claims

    cfg = GatewayConfig(state_dir=str(tmp_path))
    app = create_app(cfg, verifier=FakeVerifier(), transport=httpx.MockTransport(handle_cups))
    headers = {"Authorization": "Bearer test-token", "Content-Type": "application/ipp"}

    with TestClient(app) as client:
        job = request(0x0002)
        job.replace(b"document-format", 0x49, b"application/pdf")
        job.groups.append(Group(2, [Attribute(0x44, b"print-color-mode", b"color")]))
        job.document = b"%PDF-1.4 fake pdf content"
        res = client.post("/ipp/print", content=job.encode(), headers=headers)
        assert res.status_code == 200
        assert seen_formats == [([b"application/vnd.cups-raw"], b"\x1bE\x1b%-123")]

        my_jobs = client.get("/v1/my-jobs", headers={"Authorization": "Bearer test-token"})
        assert my_jobs.status_code == 200
        items = my_jobs.json()["jobs"]
        assert len(items) == 1
        assert items[0]["id"] == 77
        assert items[0]["preRasterized"] is True

        cancel = client.post("/v1/my-jobs/77/cancel", headers={"Authorization": "Bearer test-token"})
        assert cancel.status_code == 200
        assert cancel.json()["ok"] is True
        assert cancelled_ids == [77]



def test_uncollated_copies_fall_back_to_native_cups():
    msg = request(0x0005)
    msg.groups.append(Group(2, [
        Attribute(0x21, b"copies", struct.pack("!i", 2)),
        Attribute(0x44, b"multiple-document-handling", b"separate-documents-uncollated-copies"),
    ]))
    assert build_filter_option_string(extract_job_options(msg)) is None


@pytest.fixture
def fake_filters(tmp_path, monkeypatch):
    filters = tmp_path / "filter"
    filters.mkdir()
    ppd = tmp_path / "printer.ppd"
    ppd.write_text("*PPD-Adobe: \"4.3\"\n")
    monkeypatch.setattr(preraster, "FILTER_DIR", filters)
    monkeypatch.setenv("FILTER_LOG", str(tmp_path / "argv.log"))
    monkeypatch.setenv("FILTER_PID", str(tmp_path / "gstoraster.pid"))

    def install(gstoraster_body):
        scripts = {
            "pdftopdf": 'echo "pdftopdf $4" >> "$FILTER_LOG"; cat "$6"',
            "gstoraster": 'echo "gstoraster $4" >> "$FILTER_LOG"; ' + gstoraster_body,
            "hpcups": 'echo "hpcups $4" >> "$FILTER_LOG"; cat; head -c 80 /dev/zero',
        }
        for name, body in scripts.items():
            script = filters / name
            script.write_text("#!/bin/sh\n" + body + "\n")
            script.chmod(0o755)
        return PreRasterizer(ppd)

    return install, tmp_path


def test_pipeline_renders_a_single_copy_because_cups_repeats_raw_files(fake_filters):
    install, tmp_path = fake_filters
    rasterizer = install("cat")
    pdf = b"%PDF-1.4 two copies requested"
    pcl = asyncio.run(rasterizer.render_pdf(pdf, {"copies": 2}, job_id=9))
    assert pcl is not None and pcl.startswith(pdf)
    # The three filters start concurrently, so only the set of logged lines is stable, not their order.
    assert sorted((tmp_path / "argv.log").read_text().splitlines()) == ["gstoraster 1", "hpcups 1", "pdftopdf 1"]


def test_pipeline_is_killed_when_the_deadline_passes(fake_filters, monkeypatch):
    install, tmp_path = fake_filters
    rasterizer = install('echo $$ > "$FILTER_PID"; exec sleep 30')
    monkeypatch.setattr(preraster, "PRERASTER_TIMEOUT_SECONDS", 0.5)
    started = time.monotonic()
    assert asyncio.run(rasterizer.render_pdf(b"%PDF-1.4 slow", {}, job_id=3)) is None
    assert time.monotonic() - started < 5
    pid = int((tmp_path / "gstoraster.pid").read_text())
    with pytest.raises(ProcessLookupError):
        os.kill(pid, 0)
