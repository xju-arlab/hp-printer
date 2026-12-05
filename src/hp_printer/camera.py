"""Private camera view and a single photo captured after CUPS job completion."""

import asyncio
import logging
import struct
import time
from contextlib import asynccontextmanager, suppress
from pathlib import Path
from tempfile import NamedTemporaryFile

import httpx
from fastapi import FastAPI, Request, Response
from fastapi.responses import HTMLResponse, JSONResponse, StreamingResponse
from starlette.middleware.trustedhost import TrustedHostMiddleware

from .camera_access import FRAME_TIME_HEADER, MAX_BATCH_BYTES, MAX_FRAME_BYTES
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
    def __init__(self, command, *, prepare=None, idle_seconds=5):
        self.command = command
        self.prepare = prepare
        self.idle_seconds = idle_seconds
        self.lock = asyncio.Lock()
        self.process = None
        self.last_request = 0.0

    async def wake(self):
        async with self.lock:
            self.last_request = time.monotonic()
            if self.process is None or self.process.returncode is not None:
                if self.prepare:
                    await self.configure_device()
                self.process = await asyncio.create_subprocess_exec(*self.command)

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
        try:
            while True:
                await asyncio.sleep(1)
                async with self.lock:
                    if time.monotonic() - self.last_request >= self.idle_seconds:
                        await self.stop()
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
            await capture.wake()
            async with asyncio.timeout(2):
                frame, captured_at = await get_camera_frame(req.app.state.http)
            if len(frame) <= MAX_FRAME_BYTES:
                return Response(frame, media_type="image/jpeg",
                                headers={**PRIVATE, FRAME_TIME_HEADER: str(captured_at)})
        except (OSError, ValueError, httpx.HTTPError, TimeoutError):
            pass  # The client retries while its job remains active, including camera warm-up.
        return Response(status_code=503, headers=PRIVATE)

    @app.get("/job-batch")
    async def job_batch(req: Request):
        if not capture:
            return Response(status_code=404, headers=PRIVATE)
        data = bytearray()
        last_frame = 0
        try:
            await capture.wake()
            async with asyncio.timeout(2):
                for index in range(6):
                    if index:
                        await asyncio.sleep(0.11)
                    frame, captured_at = await get_camera_frame(req.app.state.http)
                    if captured_at <= last_frame:
                        continue
                    if len(frame) > MAX_FRAME_BYTES or len(data) + len(frame) + 12 > MAX_BATCH_BYTES:
                        break
                    data.extend(struct.pack("!QI", captured_at, len(frame)))
                    data.extend(frame)
                    last_frame = captured_at
        except (OSError, ValueError, httpx.HTTPError, TimeoutError):
            pass
        if data:
            return Response(bytes(data), media_type="application/octet-stream", headers=PRIVATE)
        return Response(status_code=503, headers=PRIVATE)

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
