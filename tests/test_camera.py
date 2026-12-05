import asyncio
import struct
import sys
import time

import httpx
import pytest
from fastapi.testclient import TestClient

from hp_printer.camera import (
    OnDemandCapture,
    camera_frames,
    capture_completed_job,
    create_camera_app,
)
from hp_printer.ipp import Attribute, Group, parse, request

JPEG = b"\xff\xd8camera frame\xff\xd9"


def test_private_camera_feed_uses_capture_timestamps_across_partial_chunks():
    def part(stamp, online):
        headers = (f"\r\n--frame\r\nContent-Length: {len(JPEG)}\r\n"
                   f"X-UStreamer-Online: {online}\r\nX-UStreamer-Grab-Time: {stamp}\r\n\r\n")
        return headers.encode() + JPEG

    data = part("1.25", "true") + part("1.30", "false") + part("1.50", "true")

    class Parts(httpx.AsyncByteStream):
        async def __aiter__(self):
            for offset in range(0, len(data), 11):
                yield data[offset:offset + 11]

    async def scenario():
        transport = httpx.MockTransport(lambda _: httpx.Response(
            200, headers={"Content-Type": "multipart/x-mixed-replace;boundary=frame"}, stream=Parts(),
        ))
        async with httpx.AsyncClient(transport=transport) as client:
            assert [frame async for frame in camera_frames(client)] == [(JPEG, 1250000000), (JPEG, 1500000000)]

    asyncio.run(scenario())


def test_recent_camera_frames_honor_cursor_without_breaking_older_clients(monkeypatch):
    capture = OnDemandCapture([])
    now = time.monotonic()
    capture.frames.extend([(now - 2, 1, JPEG), *((now, stamp, JPEG) for stamp in range(2, 32))])

    async def already_awake(_client):
        pass

    monkeypatch.setattr(capture, "wake", already_awake)

    async def scenario():
        legacy = await capture.frames_after(None, None)
        assert [stamp for stamp, _image in legacy] == list(range(26, 32))
        current = await capture.frames_after(None, 0)
        assert [stamp for stamp, _image in current] == list(range(8, 32))
        next_batch = await capture.frames_after(None, 29)
        assert [stamp for stamp, _image in next_batch] == [30, 31]
        capture.frames.extend((now, stamp, JPEG) for stamp in range(32, 70))
        buffered = await capture.frames_after(None, 2, limit=48, since=now - 1)
        assert [stamp for stamp, _image in buffered] == list(range(3, 51))
        warm = await capture.frames_after(None, None, limit=1, since=now)
        assert warm == []
        await capture.stop()
        assert not capture.frames

    asyncio.run(scenario())


def test_camera_process_starts_on_request_and_stops_when_idle():
    async def scenario():
        capture = OnDemandCapture([sys.executable, "-c", "import time; time.sleep(30)"], idle_seconds=0.05)
        watcher = asyncio.create_task(capture.stop_when_idle())
        try:
            assert capture.process is None
            await capture.wake()
            process = capture.process
            assert process.returncode is None
            await capture.wake()
            assert capture.process is process
            await asyncio.wait_for(process.wait(), timeout=3)
            assert process.returncode is not None
        finally:
            watcher.cancel()
            await asyncio.gather(watcher, return_exceptions=True)

    asyncio.run(scenario())


def jobs_response(jobs):
    message = request()
    message.code = 0
    for job_id, state, completed_at in jobs:
        message.groups.append(Group(2, [
            Attribute(0x21, b"job-id", struct.pack("!i", job_id)),
            Attribute(0x23, b"job-state", struct.pack("!i", state)),
            Attribute(0x21, b"time-at-completed", struct.pack("!i", completed_at)),
        ]))
    return httpx.Response(200, content=message.encode())


def test_tail_capture_ignores_failed_jobs_and_retries_without_overwriting(tmp_path):
    tail = tmp_path / "latest.jpg"
    tail.write_bytes(b"previous photo")
    online = False
    photo_requests = 0
    jobs = [(7, 9, 95), (10, 7, 99), (9, 8, 98), (5, 9, 97)]

    def backend(req):
        nonlocal photo_requests
        if req.method == "POST":
            query = parse(req.content)
            assert query.code == 0x000A
            assert query.values(b"which-jobs", 1) == [b"completed"]
            assert query.values(b"requested-attributes", 1) == [
                b"job-id", b"job-state", b"time-at-completed",
            ]
            return jobs_response(jobs)
        assert req.url.path == "/snapshot"
        photo_requests += 1
        return httpx.Response(200, headers={"Content-Type": "image/jpeg",
                                           "X-UStreamer-Online": str(online).lower()}, content=JPEG)

    async def scenario():
        nonlocal online
        async with httpx.AsyncClient(transport=httpx.MockTransport(backend)) as client:
            with pytest.raises(ValueError, match="no live frame"):
                await capture_completed_job(client, tail, (90, 0), now=100)
            assert tail.read_bytes() == b"previous photo"

            online = True
            last = await capture_completed_job(client, tail, (90, 0), now=101)
            assert last == (97, 5)
            assert tail.read_bytes() == JPEG
            assert list(tmp_path.iterdir()) == [tail]

            assert await capture_completed_job(client, tail, last, now=102) == last
            jobs.append((11, 9, 103))
            assert await capture_completed_job(client, tail, last, now=140) == (103, 11)
            assert photo_requests == 2

    asyncio.run(scenario())


def test_loopback_page_status_stream_and_tail(tmp_path):
    camera_available = True
    content_type = "multipart/x-mixed-replace;boundary=frame"
    multipart = b"--frame\r\nContent-Type: image/jpeg\r\n\r\n" + JPEG + b"\r\n--frame--\r\n"

    def backend(req):
        match req.url.path:
            case "/state":
                return httpx.Response(200, json={"result": {"source": {"online": camera_available}}})
            case "/stream":
                if not camera_available:
                    raise httpx.ConnectError("camera offline")
                return httpx.Response(200, headers={"Content-Type": content_type,
                                                   "Set-Cookie": "upstream=1"}, content=multipart)
            case "/v1/status":
                return httpx.Response(200, json={"stateLabel": "空闲", "paperLabel": "未报告缺纸",
                                                 "extra": "omitted"})
            case _:
                return jobs_response([])

    app = create_camera_app(tmp_path, transport=httpx.MockTransport(backend))
    with TestClient(app, base_url="http://127.0.0.1:8766") as client:
        page = client.get("/")
        assert "仅看尾图" in page.text
        assert "frame-ancestors 'none'" in page.headers["Content-Security-Policy"]
        assert client.get("/stream", headers={"Host": "public.example"}).status_code == 400
        assert client.get("/tail.jpg").status_code == 404
        assert client.get("/status").json() == {
            "cameraOnline": True, "tailCapturedAt": None,
            "printer": {"stateLabel": "空闲", "paperLabel": "未报告缺纸"},
        }

        live = client.get("/stream")
        assert live.headers["Content-Type"] == content_type
        assert "Set-Cookie" not in live.headers
        assert live.headers["Cross-Origin-Resource-Policy"] == "same-origin"
        assert live.content == multipart

        camera_available = False
        (tmp_path / "latest.jpg").write_bytes(JPEG)
        assert client.get("/stream").status_code == 503
        status = client.get("/status").json()
        assert status["cameraOnline"] is False
        assert status["tailCapturedAt"] > 0
        assert client.get("/tail.jpg").content == JPEG
