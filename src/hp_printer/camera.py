"""Private camera view and a single photo captured after CUPS job completion."""

import asyncio
import logging
import struct
import time
from collections import deque
from contextlib import asynccontextmanager, suppress
from pathlib import Path
from tempfile import NamedTemporaryFile

import httpx
from fastapi import FastAPI, Query, Request, Response
from fastapi.responses import HTMLResponse, JSONResponse, StreamingResponse
from starlette.middleware.trustedhost import TrustedHostMiddleware

from .camera_access import (
    FRAME_TIME_HEADER,
    MAX_BATCH_BYTES,
    MAX_BATCH_FRAMES,
    MAX_BUFFERED_BATCH_FRAMES,
    MAX_FRAME_BYTES,
    MAX_FRAME_CURSOR,
)
from .config import GatewayConfig
from .ipp import MAX_ATTRIBUTES, Attribute, IPPError, Message, parse, request

log = logging.getLogger(__name__)
CAPTURE_URL = "http://127.0.0.1:8767"
PRINTER_STATUS_URL = "http://127.0.0.1:8765/v1/status"
CUPS_URL = GatewayConfig.cups_url
PAGE = Path(__file__).with_name("camera.html")
POLL_INTERVAL = 3
MAX_CAPTURE_AGE = 30
MAX_JPEG_BYTES = 4 * 1024 * 1024
PRIVATE = {"Cache-Control": "no-store", "Cross-Origin-Resource-Policy": "same-origin"}


class OnDemandCapture:
    def __init__(self, command, *, prepare=None, idle_seconds=3):
        self.command = command
        self.prepare = prepare
        self.idle_seconds = idle_seconds
        self.lock = asyncio.Lock()
        self.process = None
        self.last_request = 0.0
        self.frames = deque(maxlen=96)
        self.frame_ready = asyncio.Event()
        self.reader = None

    async def wake(self, client=None):
        async with self.lock:
            self.last_request = time.monotonic()
            if self.process is None or self.process.returncode is not None:
                await self.stop()
                if self.prepare:
                    await self.configure_device()
                self.process = await asyncio.create_subprocess_exec(*self.command)
            if client is not None and self.reader is None:
                self.reader = asyncio.create_task(self.sample_frames(client))

    async def sample_frames(self, client):
        while True:
            try:
                async for image, stamp in camera_frames(client):
                    if not self.frames or stamp > self.frames[-1][1]:
                        self.frames.append((time.monotonic(), stamp, image))
                        self.frame_ready.set()
            except (httpx.HTTPError, ValueError, TimeoutError):
                pass  # The device may still be completing its first exposure.
            await asyncio.sleep(0.02)

    async def frames_after(self, client, after, *, limit=MAX_BATCH_FRAMES, since=0):
        await self.wake(client)
        if limit == 1 and after is None:
            # Fast pre-warm call from gateway; capture & stream reader are now running.
            return []

        def fresh():
            cutoff = max(since, time.monotonic() - (3.2 if limit > MAX_BATCH_FRAMES else 1.1))
            return [(stamp, image) for received, stamp, image in self.frames
                    if received >= cutoff and stamp > (after or 0)]

        frames = fresh()
        if not frames:
            # On cold start (after is 0/None), wait slightly longer for the first exposure
            # instead of bouncing a 503 back through the tunnel.
            wait_seconds = 0.60 if not after else 0.25
            self.frame_ready.clear()
            with suppress(TimeoutError):
                await asyncio.wait_for(self.frame_ready.wait(), timeout=wait_seconds)
            frames = fresh()
        if after is None:
            return frames[-6:]
        if after == 0 or limit <= MAX_BATCH_FRAMES:
            return frames[-limit:]
        return frames[:limit]

    async def configure_device(self):
        try:
            setup = await asyncio.create_subprocess_exec(*self.prepare)
        except OSError:
            log.warning("Cannot start camera frame-rate configuration")
            return
        try:
            if await asyncio.wait_for(setup.wait(), timeout=2):
                log.warning("Camera did not accept fixed frame cadence")
        except TimeoutError:
            with suppress(ProcessLookupError):
                setup.kill()
            await setup.wait()

    async def stop(self):
        if self.reader is not None:
            self.reader.cancel()
            await asyncio.gather(self.reader, return_exceptions=True)
            self.reader = None
        self.frames.clear()
        self.frame_ready.clear()
        if self.process is None or self.process.returncode is not None:
            return
        with suppress(ProcessLookupError):
            self.process.terminate()
        try:
            await asyncio.wait_for(self.process.wait(), timeout=3)
        except TimeoutError:
            with suppress(ProcessLookupError):
                self.process.kill()
            await self.process.wait()

    async def stop_when_idle(self):
        delay = self.idle_seconds
        try:
            while True:
                await asyncio.sleep(delay)
                async with self.lock:
                    remaining = self.idle_seconds - (time.monotonic() - self.last_request)
                    if remaining <= 0:
                        await self.stop()
                    delay = max(0.01, remaining) if remaining > 0 else self.idle_seconds
        finally:
            await self.stop()


def integer(job: Message, name: bytes) -> int:
    values = job.values(name)
    if len(values) == 1 and len(values[0]) == 4:
        return struct.unpack("!i", values[0])[0]
    return 0


async def read_body(response: httpx.Response, limit: int) -> bytes:
    response.raise_for_status()
    content = bytearray()
    async for chunk in response.aiter_bytes():
        if len(content) + len(chunk) > limit:
            raise ValueError("Upstream response exceeds size limit")
        content.extend(chunk)
    return bytes(content)


async def latest_completion(client: httpx.AsyncClient) -> tuple[int, int]:
    query = request(0x000A, CUPS_URL.replace("http://", "ipp://", 1))
    query.groups[0].attributes.extend([
        Attribute(0x44, b"which-jobs", b"completed"),
        Attribute(0x21, b"limit", struct.pack("!i", 20)),
        Attribute(0x44, b"requested-attributes", b"job-id"),
        Attribute(0x44, b"", b"job-state"),
        Attribute(0x44, b"", b"time-at-completed"),
    ])
    async with client.stream("POST", CUPS_URL, content=query.encode(),
                             headers={"Content-Type": "application/ipp"}) as response:
        result = parse(await read_body(response, MAX_ATTRIBUTES), allow_document=False)
    if result.code >= 0x0400:
        raise IPPError(f"CUPS Get-Jobs failed ({result.code:#06x})")

    latest = (0, 0)
    for group in result.groups:
        if group.tag != 2:
            continue
        job = Message(result.version, result.code, result.request_id, [group])
        completed_at = integer(job, b"time-at-completed")
        job_id = integer(job, b"job-id")
        if integer(job, b"job-state") == 9 and completed_at > 0 and job_id > 0:
            latest = max(latest, (completed_at, job_id))
    return latest


async def get_camera_frame(client: httpx.AsyncClient) -> tuple[bytes, int]:
    async with client.stream("GET", f"{CAPTURE_URL}/snapshot") as response:
        if (response.headers.get("X-UStreamer-Online") != "true"
                or response.headers.get("Content-Type") != "image/jpeg"):
            raise ValueError("Camera has no live frame")
        image = await read_body(response, MAX_JPEG_BYTES)
        try:
            captured_at = int(float(response.headers["X-UStreamer-Grab-Timestamp"]) * 1_000_000_000)
        except (KeyError, ValueError, OverflowError):
            captured_at = time.monotonic_ns()
    if not image.startswith(b"\xff\xd8") or not image.endswith(b"\xff\xd9"):
        raise ValueError("Invalid camera JPEG")
    return image, captured_at


async def camera_frames(client: httpx.AsyncClient):
    """Read each capture from the private µStreamer feed without polling snapshots."""
    async with client.stream("GET", f"{CAPTURE_URL}/stream?extra_headers=1", timeout=2) as response:
        response.raise_for_status()
        if not response.headers.get("Content-Type", "").startswith("multipart/x-mixed-replace;"):
            raise ValueError("Camera stream has an unexpected content type")
        buffer = bytearray()
        async for chunk in response.aiter_bytes():
            buffer.extend(chunk)
            while buffer:
                header_end = buffer.find(b"\r\n\r\n")
                if header_end < 0:
                    if len(buffer) > 4096:
                        raise ValueError("Camera stream headers are too large")
                    break
                headers = {}
                for line in buffer[:header_end].splitlines():
                    if b":" in line:
                        key, value = line.split(b":", 1)
                        headers[bytes(key).lower()] = bytes(value).strip()
                try:
                    length = int(headers[b"content-length"])
                except (KeyError, ValueError) as exc:
                    raise ValueError("Camera stream frame has no valid length") from exc
                if not 4 <= length <= MAX_FRAME_BYTES:
                    raise ValueError("Camera stream frame exceeds size limits")
                start = header_end + 4
                end = start + length
                if len(buffer) < end:
                    break
                image = bytes(buffer[start:end])
                del buffer[:end]
                if headers.get(b"x-ustreamer-online") != b"true":
                    continue
                try:
                    stamp = int(float(headers[b"x-ustreamer-grab-time"]) * 1_000_000_000)
                except (KeyError, ValueError, OverflowError):
                    stamp = time.monotonic_ns()
                if 0 < stamp <= MAX_FRAME_CURSOR and image.startswith(b"\xff\xd8") and image.endswith(b"\xff\xd9"):
                    yield image, stamp


def save_frame(destination: Path, frame: bytes) -> None:
    with NamedTemporaryFile(dir=destination.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            output.write(frame)
            output.close()
            temporary.replace(destination)
        finally:
            temporary.unlink(missing_ok=True)


async def capture_completed_job(client, tail, previous, *, now):
    latest = await latest_completion(client)
    if latest <= previous or latest[0] > now:
        return previous
    if now - latest[0] <= MAX_CAPTURE_AGE:
        frame, _ = await get_camera_frame(client)
        await asyncio.to_thread(save_frame, tail, frame)
    return latest


async def watch_completions(client, tail):
    # CUPS reports whole seconds. Start from the preceding second so a job
    # finishing during service startup can still trigger a capture.
    previous = (int(time.time()) - 1, 2**31 - 1)
    while True:
        try:
            async with asyncio.timeout(8):
                previous = await capture_completed_job(client, tail, previous, now=time.time())
        except (httpx.HTTPError, ValueError, OSError, TimeoutError) as exc:
            log.debug("Tail capture postponed: %s", exc)
        await asyncio.sleep(POLL_INTERVAL)


async def camera_online(client):
    try:
        response = await client.get(f"{CAPTURE_URL}/state")
        response.raise_for_status()
        return response.json()["result"]["source"]["online"] is True
    except (httpx.HTTPError, ValueError, KeyError, TypeError):
        return False


async def printer_labels(client):
    try:
        response = await client.get(PRINTER_STATUS_URL, timeout=6)
        response.raise_for_status()
        data = response.json()
        return {name: data[name] for name in ("stateLabel", "paperLabel")}
    except (httpx.HTTPError, ValueError, KeyError, TypeError):
        return None


def create_camera_app(state_dir: Path, *, transport=None, capture=None):
    tail = state_dir / "latest.jpg"

    @asynccontextmanager
    async def lifespan(app):
        state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        async with httpx.AsyncClient(trust_env=False, timeout=5, transport=transport) as client:
            app.state.http = client
            tasks = [asyncio.create_task(watch_completions(client, tail))]
            if capture:
                tasks.append(asyncio.create_task(capture.stop_when_idle()))
            try:
                yield
            finally:
                for task in tasks:
                    task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)

    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)
    app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])

    @app.get("/")
    def index():
        return HTMLResponse(PAGE.read_text(encoding="utf-8"), headers={
            **PRIVATE,
            "Content-Security-Policy": "default-src 'self'; "
            "script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
            "frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
        })

    @app.get("/status")
    async def status(req: Request):
        online, printer = await asyncio.gather(
            camera_online(req.app.state.http), printer_labels(req.app.state.http),
        )
        try:
            captured_at = tail.stat().st_mtime
        except FileNotFoundError:
            captured_at = None
        return JSONResponse({"cameraOnline": online, "printer": printer,
                             "tailCapturedAt": captured_at}, headers=PRIVATE)

    @app.get("/tail.jpg")
    def tail_image():
        try:
            frame = tail.read_bytes()
        except FileNotFoundError:
            return Response(status_code=404, headers=PRIVATE)
        return Response(frame, media_type="image/jpeg", headers=PRIVATE)

    @app.get("/job-frame")
    async def job_frame(req: Request):
        if not capture:
            return Response(status_code=404, headers=PRIVATE)
        try:
            await capture.wake(req.app.state.http)
            if capture.frames:
                received, captured_at, frame = capture.frames[-1]
                if time.monotonic() - received <= 0.6 and len(frame) <= MAX_FRAME_BYTES:
                    return Response(frame, media_type="image/jpeg",
                                    headers={**PRIVATE, FRAME_TIME_HEADER: str(captured_at)})
            async with asyncio.timeout(2):
                frame, captured_at = await get_camera_frame(req.app.state.http)
            if len(frame) <= MAX_FRAME_BYTES:
                return Response(frame, media_type="image/jpeg",
                                headers={**PRIVATE, FRAME_TIME_HEADER: str(captured_at)})
        except (OSError, ValueError, httpx.HTTPError, TimeoutError):
            pass  # The client retries while its job remains active, including camera warm-up.
        return Response(status_code=503, headers=PRIVATE)

    @app.get("/job-batch")
    async def job_batch(req: Request, after: int | None = Query(None, ge=0, le=MAX_FRAME_CURSOR),
                        limit: int = Query(MAX_BATCH_FRAMES, ge=1, le=MAX_BUFFERED_BATCH_FRAMES),
                        since: float = Query(0, ge=0)):
        if not capture:
            return Response(status_code=404, headers=PRIVATE)
        try:
            frames = await capture.frames_after(req.app.state.http, after, limit=limit, since=since)
        except OSError:
            return Response(status_code=503, headers=PRIVATE)
        if not frames:
            return Response(status_code=204 if capture.frames else 503, headers=PRIVATE)
        # A resume request can ask for the rest of the sequence in its next batch.
        chunks = []
        total = 0
        for stamp, image in frames:
            total += len(image) + 12
            if total > MAX_BATCH_BYTES:
                break
            chunks.append(struct.pack("!QI", stamp, len(image)) + image)
        return Response(b"".join(chunks), media_type="application/octet-stream", headers=PRIVATE)

    @app.get("/stream")
    async def stream(req: Request):
        if capture:
            return Response(status_code=403, headers=PRIVATE)
        client = req.app.state.http
        upstream_request = client.build_request("GET", f"{CAPTURE_URL}/stream")
        try:
            upstream = await client.send(upstream_request, stream=True)
        except httpx.HTTPError:
            return Response(status_code=503, headers=PRIVATE)

        content_type = upstream.headers.get("content-type", "")
        if upstream.status_code != 200 or not content_type.startswith("multipart/x-mixed-replace;"):
            await upstream.aclose()
            return Response(status_code=503, headers=PRIVATE)

        async def frames():
            try:
                async for chunk in upstream.aiter_bytes():
                    yield chunk
            except httpx.HTTPError:
                pass  # The browser can fall back to the tail image on disconnect.
            finally:
                await upstream.aclose()

        return StreamingResponse(frames(), media_type=content_type, headers=PRIVATE)

    return app
