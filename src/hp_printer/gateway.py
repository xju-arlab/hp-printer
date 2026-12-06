import asyncio
import json
import logging
import os
import sqlite3
import threading
import time
from contextlib import asynccontextmanager
from pathlib import Path

import httpx
from fastapi import FastAPI, HTTPException, Query, Request, Response

from . import __version__
from .auth import SIGNING_KEY_REFRESH_SECONDS, AuthError, TokenVerifier, owner_key
from .camera_access import (
    CAMERA_BATCH_PATH,
    CAMERA_FRAME_PATH,
    FRAME_TIME_HEADER,
    LOCAL_CAMERA_BATCH,
    LOCAL_CAMERA_FRAME,
    MAX_BATCH_BYTES,
    MAX_BATCH_FRAMES,
    MAX_BUFFERED_BATCH_FRAMES,
    MAX_FRAME_BYTES,
    MAX_FRAME_CURSOR,
    PRIVATE_FRAME,
    CameraAccess,
    monitor_key,
)
from .campus_peer import CAMPUS_SOCKET, enroll_peer, valid_key
from .config import CAMPUS_PATH, MAX_DOCUMENT_BYTES, MAX_PRINT_REQUEST_BYTES, GatewayConfig
from .ipp import (
    CREATE_OPERATIONS,
    JOB_OPERATIONS,
    MAX_ATTRIBUTES,
    Attribute,
    IPPError,
    Message,
    parse,
    prepare_request,
    response_error,
)
from .ipp import (
    request as ipp_request,
)
from .preraster import PreRasterizer
from .status import DEFAULT_DEVICE_URL, PrinterStatus

log = logging.getLogger("uvicorn.error.hp_printer.gateway")


class JobOwners:
    def __init__(self, path: Path):
        self.path = path
        self._lock = threading.Lock()
        self._db = sqlite3.connect(self.path, timeout=10, check_same_thread=False)
        with self._lock:
            self._db.execute("PRAGMA journal_mode=WAL")
            self._db.execute("PRAGMA synchronous=NORMAL")
            self._db.execute("CREATE TABLE IF NOT EXISTS jobs (id INTEGER PRIMARY KEY, owner TEXT NOT NULL)")
            self._db.commit()

    def close(self):
        with self._lock:
            self._db.close()

    def record(self, job_id: int, owner: str):
        with self._lock:
            self._db.execute("INSERT OR REPLACE INTO jobs (id, owner) VALUES (?, ?)", (job_id, owner))
            self._db.commit()

    def owns(self, job_id: int, owner: str) -> bool:
        with self._lock:
            return self._db.execute("SELECT 1 FROM jobs WHERE id=? AND owner=?", (job_id, owner)).fetchone() is not None


def create_app(config: GatewayConfig | None = None, *, verifier=None, transport=None) -> FastAPI:
    config = config or GatewayConfig()
    state_dir = Path(config.state_dir)
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    owners = JobOwners(state_dir / "jobs.db")
    warm_signing_keys = verifier is None
    verifier = verifier or TokenVerifier(config.issuer, config.client_id, config.required_group)
    concurrency = asyncio.Semaphore(4)
    printer_status = PrinterStatus(config.cups_url, config.device_url)
    camera_access = CameraAccess(config.cups_url)
    preraster = PreRasterizer(state_dir / "HP_DeskJet_4900.ppd")
    prerasterized_jobs: set[int] = set()
    warming_tasks: set[asyncio.Task] = set()
    last_printer_wake = 0.0

    async def refresh_signing_keys():
        while True:
            started = time.perf_counter()
            try:
                await asyncio.to_thread(verifier.refresh_signing_keys)
            except AuthError:
                log.warning("Printer signing key refresh failed; retrying in 20 seconds")
                await asyncio.sleep(20)
            else:
                log.info("Printer signing keys refreshed in %.0f ms", (time.perf_counter() - started) * 1000)
                await asyncio.sleep(SIGNING_KEY_REFRESH_SECONDS)

    @asynccontextmanager
    async def lifespan(app):
        app.state.http = httpx.AsyncClient(
            trust_env=False, transport=transport,
            limits=httpx.Limits(max_connections=32, max_keepalive_connections=16, keepalive_expiry=60),
            timeout=httpx.Timeout(180, connect=5), follow_redirects=False,
        )
        keys = asyncio.create_task(refresh_signing_keys()) if warm_signing_keys else None
        try:
            yield
        finally:
            if keys is not None:
                keys.cancel()
                await asyncio.gather(keys, return_exceptions=True)
            for task in warming_tasks:
                task.cancel()
            await asyncio.gather(*warming_tasks, return_exceptions=True)
            await app.state.http.aclose()
            owners.close()

    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)

    def identity(req: Request):
        header = req.headers.get("authorization", "")
        if not header.startswith("Bearer "):
            raise HTTPException(401, "Authentik login required", headers={"WWW-Authenticate": "Bearer"})
        try:
            return verifier.verify(header[7:])
        except AuthError as exc:
            raise HTTPException(401, str(exc), headers={"WWW-Authenticate": "Bearer"}) from None

    @app.get("/health")
    def health():
        return {"service": "hp-printer", "version": __version__, "revision": os.getenv("HP_PRINTER_REVISION", "unknown"),
                "jobCamera": config.job_camera}

    @app.get("/")
    def index():
        return Response("算法实验室打印服务。设备状态 API：/v1/status", media_type="text/plain")

    @app.get("/v1/status")
    async def status(req: Request, response: Response):
        response.headers["Cache-Control"] = "no-store"
        response.headers["Access-Control-Allow-Origin"] = "*"
        return await printer_status.get(req.app.state.http)

    @app.get("/v1/me")
    def me(req: Request):
        claims = identity(req)
        return {"authorized": True, "username": claims.get("preferred_username", ""), "emailVerified": True}

    async def cups_queue_busy(client: httpx.AsyncClient) -> bool:
        try:
            probe = ipp_request(0x000B)
            probe.replace(b"requested-attributes", 0x44, b"printer-state")
            probe.groups[0].attributes.append(Attribute(0x44, b"", b"queued-job-count"))
            reply = await client.post(config.cups_url, content=probe.encode(),
                                      headers={"Content-Type": "application/ipp"}, timeout=2)
            if reply.status_code != 200:
                return False
            parsed = parse(reply.content, allow_document=False)
            state_vals = parsed.values(b"printer-state", 4)
            queued_vals = parsed.values(b"queued-job-count", 4)
            state = int.from_bytes(state_vals[0], "big") if state_vals and len(state_vals[0]) == 4 else 3
            queued = int.from_bytes(queued_vals[0], "big") if queued_vals and len(queued_vals[0]) == 4 else 0
            return state == 4 or queued > 0
        except (httpx.HTTPError, IPPError):
            return False

    @app.get("/v1/my-jobs")
    async def my_jobs(req: Request):
        claims = await asyncio.to_thread(identity, req)
        owner = owner_key(claims)
        client = req.app.state.http
        query = ipp_request(0x000A)
        query.replace(b"requesting-user-name", 0x42, owner.encode())
        query.replace(b"my-jobs", 0x22, b"\x01")
        query.replace(b"which-jobs", 0x44, b"all")
        attrs = [
            b"job-id", b"job-name", b"job-state", b"job-originating-user-name",
            b"time-at-creation", b"time-at-completed",
        ]
        query.replace(b"requested-attributes", 0x44, attrs[0])
        query.groups[0].attributes.extend(Attribute(0x44, b"", item) for item in attrs[1:])
        try:
            reply = await client.post(config.cups_url, content=query.encode(),
                                      headers={"Content-Type": "application/ipp"}, timeout=5)
            if reply.status_code != 200:
                raise HTTPException(502, "CUPS unavailable")
            parsed = parse(reply.content, allow_document=False)
        except (httpx.HTTPError, IPPError):
            raise HTTPException(503, "CUPS unavailable") from None
        jobs = []
        for group in parsed.groups:
            if group.tag != 2:
                continue
            item = Message(parsed.version, parsed.code, parsed.request_id, [group])
            jid = item.job_id()
            if not jid or not owners.owns(jid, owner):
                continue
            if item.values(b"job-originating-user-name") != [owner.encode()]:
                continue
            state_vals = item.values(b"job-state")
            created_vals = item.values(b"time-at-creation")
            completed_vals = item.values(b"time-at-completed")
            name_vals = item.values(b"job-name")
            jobs.append({
                "id": jid,
                "name": name_vals[0].decode("utf-8", errors="replace")[:120] if name_vals else "未命名文档",
                "state": int.from_bytes(state_vals[0], "big") if state_vals and len(state_vals[0]) == 4 else 3,
                "created": int.from_bytes(created_vals[0], "big") if created_vals and len(created_vals[0]) == 4 else 0,
                "completed": int.from_bytes(completed_vals[0], "big") if completed_vals and len(completed_vals[0]) == 4 else 0,
                "preRasterized": jid in prerasterized_jobs,
            })
        jobs.sort(key=lambda j: (j["created"], j["id"]))
        return Response(
            json.dumps({"jobs": jobs[-20:], "serverTime": int(time.time())}, ensure_ascii=False),
            media_type="application/json",
            headers=PRIVATE_FRAME,
        )

    @app.post("/v1/my-jobs/{job_id}/cancel")
    async def cancel_my_job(job_id: int, req: Request):
        claims = await asyncio.to_thread(identity, req)
        owner = owner_key(claims)
        if job_id <= 0 or not owners.owns(job_id, owner):
            raise HTTPException(404, "Job not found")
        import struct

        client = req.app.state.http
        ownership = ipp_request(0x0009)
        ownership.replace(b"job-id", 0x21, struct.pack("!i", job_id))
        ownership.replace(b"requesting-user-name", 0x42, owner.encode())
        ownership.replace(b"requested-attributes", 0x44, b"job-originating-user-name")
        try:
            check = await client.post(config.cups_url, content=ownership.encode(),
                                      headers={"Content-Type": "application/ipp"}, timeout=5)
            current = parse(check.content, allow_document=False)
            if check.status_code != 200 or current.code >= 0x0400 or current.values(b"job-originating-user-name") != [owner.encode()]:
                raise HTTPException(404, "Job not found")
            cancel = ipp_request(0x0008)
            cancel.replace(b"job-id", 0x21, struct.pack("!i", job_id))
            cancel.replace(b"requesting-user-name", 0x42, owner.encode())
            reply = await client.post(config.cups_url, content=cancel.encode(),
                                      headers={"Content-Type": "application/ipp"}, timeout=5)
            cancelled = parse(reply.content, allow_document=False)
            if reply.status_code != 200 or cancelled.code >= 0x0400:
                return Response(json.dumps({"ok": False, "code": hex(cancelled.code)}),
                                status_code=409, media_type="application/json", headers=PRIVATE_FRAME)
        except (httpx.HTTPError, IPPError):
            raise HTTPException(503, "CUPS unavailable") from None
        return Response(json.dumps({"ok": True}), media_type="application/json", headers=PRIVATE_FRAME)

    @app.post(CAMPUS_PATH)
    async def campus_peer(req: Request):
        if not config.campus_enrollment:
            raise HTTPException(404)
        claims = await asyncio.to_thread(identity, req)
        data = bytearray()
        async for chunk in req.stream():
            if len(data) + len(chunk) > 128:
                raise HTTPException(413)
            data.extend(chunk)
        try:
            key = json.loads(data)["public_key"]
        except (ValueError, KeyError, TypeError):
            raise HTTPException(400, "WireGuard public key required") from None
        if not valid_key(key):
            raise HTTPException(400, "Invalid WireGuard public key")
        try:
            result = await asyncio.wait_for(
                enroll_peer(CAMPUS_SOCKET, owner_key(claims), key), timeout=8,
            )
        except (OSError, TimeoutError, ValueError):
            raise HTTPException(503, "Campus enrollment temporarily unavailable") from None
        if result["status"] != 200:
            raise HTTPException(result["status"], "Campus enrollment did not complete")
        return Response(json.dumps({key: result[key] for key in ("peer_key", "endpoint", "address")}),
                        media_type="application/json", headers=PRIVATE_FRAME)

    @app.get(CAMERA_FRAME_PATH)
    async def job_camera(req: Request):
        if not config.job_camera:
            return Response(status_code=404, headers=PRIVATE_FRAME)
        claims = await asyncio.to_thread(identity, req)
        client = req.app.state.http
        owner = owner_key(claims)
        device = monitor_key(req.headers)
        try:
            since = await camera_access.view_since(client, owner, device)
            if since is None:
                return Response(status_code=403, headers=PRIVATE_FRAME)
            camera_access.authorize_device(owner, device, claims.get("exp"))
            async with client.stream("GET", LOCAL_CAMERA_FRAME, timeout=3) as frame:
                if frame.status_code != 200 or frame.headers.get("Content-Type") != "image/jpeg":
                    return Response(status_code=503, headers=PRIVATE_FRAME)
                data = bytearray()
                async for chunk in frame.aiter_bytes():
                    if len(data) + len(chunk) > MAX_FRAME_BYTES:
                        return Response(status_code=502, headers=PRIVATE_FRAME)
                    data.extend(chunk)
                captured_at = frame.headers.get(FRAME_TIME_HEADER, "")
            if await camera_access.view_since(client, owner, device) != since:
                return Response(status_code=403, headers=PRIVATE_FRAME)
            headers = {**PRIVATE_FRAME, FRAME_TIME_HEADER: captured_at} if captured_at else PRIVATE_FRAME
            return Response(bytes(data), media_type="image/jpeg", headers=headers)
        except (httpx.HTTPError, IPPError):
            return Response(status_code=503, headers=PRIVATE_FRAME)

    @app.get(CAMERA_BATCH_PATH)
    async def camera_batch(req: Request, after: int | None = Query(None, ge=0, le=MAX_FRAME_CURSOR),
                           limit: int = Query(MAX_BATCH_FRAMES, ge=1, le=MAX_BUFFERED_BATCH_FRAMES)):
        if not config.job_camera:
            return Response(status_code=404, headers=PRIVATE_FRAME)
        device = monitor_key(req.headers)
        owner = camera_access.device_owner(device)
        if owner is None:
            return Response(status_code=401, headers=PRIVATE_FRAME)
        client = req.app.state.http
        try:
            since = await camera_access.view_since(client, owner, device)
            if since is None:
                return Response(status_code=403, headers=PRIVATE_FRAME)
            params = {"limit": limit, "since": since}
            if after is not None:
                params["after"] = after
            async with client.stream("GET", LOCAL_CAMERA_BATCH, params=params, timeout=3) as batch:
                if batch.status_code == 204:
                    return Response(status_code=204, headers=PRIVATE_FRAME)
                if batch.status_code != 200 or batch.headers.get("Content-Type") != "application/octet-stream":
                    return Response(status_code=503, headers=PRIVATE_FRAME)
                data = bytearray()
                async for chunk in batch.aiter_bytes():
                    if len(data) + len(chunk) > MAX_BATCH_BYTES:
                        return Response(status_code=502, headers=PRIVATE_FRAME)
                    data.extend(chunk)
            if camera_access.device_owner(device) != owner or await camera_access.view_since(client, owner, device) != since:
                return Response(status_code=403, headers=PRIVATE_FRAME)
            return Response(bytes(data), media_type="application/octet-stream", headers=PRIVATE_FRAME)
        except (httpx.HTTPError, IPPError):
            return Response(status_code=503, headers=PRIVATE_FRAME)

    def warm_camera(client, since):
        async def prepare():
            try:
                await client.get(LOCAL_CAMERA_BATCH, params={"since": since, "limit": 1}, timeout=2)
            except httpx.HTTPError:
                pass  # The monitor can retry after the camera becomes available.

        task = asyncio.create_task(prepare())
        warming_tasks.add(task)
        task.add_done_callback(warming_tasks.discard)

    def wake_printer(client):
        nonlocal last_printer_wake
        # Only pre-wake multi-connection network IPP devices (never contend with single-interface USB).
        if config.device_url == DEFAULT_DEVICE_URL:
            return
        now = time.monotonic()
        if now - last_printer_wake < 5.0:
            return
        last_printer_wake = now

        async def nudge():
            try:
                probe = ipp_request(0x000B, config.device_url.replace("http://", "ipp://", 1))
                probe.replace(b"requested-attributes", 0x44, b"printer-state")
                await client.post(config.device_url, content=probe.encode(),
                                  headers={"Content-Type": "application/ipp"}, timeout=4)
            except httpx.HTTPError:
                pass

        task = asyncio.create_task(nudge())
        warming_tasks.add(task)
        task.add_done_callback(warming_tasks.discard)

    async def read_print(req, begin_upload):
        data = bytearray()
        inspect_header = config.job_camera and bool(monitor_key(req.headers))
        async with asyncio.timeout(120):
            async for chunk in req.stream():
                if len(data) + len(chunk) > min(config.max_request_bytes, MAX_PRINT_REQUEST_BYTES):
                    raise HTTPException(413, "Print document limit is 50 MB")
                data.extend(chunk)
                if not inspect_header:
                    continue
                # The initial IPP attributes are small even when the document is large.
                try:
                    header = parse(bytes(data[:MAX_ATTRIBUTES]))
                except IPPError:
                    inspect_header = len(data) < MAX_ATTRIBUTES
                    continue
                if header.code in (0x0002, 0x0004, 0x0005):
                    wake_printer(req.app.state.http)
                if header.code == 0x0002 and header.document:
                    warm_camera(req.app.state.http, time.monotonic())
                    inspect_header = False
                elif header.code != 0x0006 or header.values(b"last-document", 1) != [b"\x01"]:
                    inspect_header = False
                elif header.document:
                    since = begin_upload(header.job_id())
                    if since is not None:
                        warm_camera(req.app.state.http, since)
                    inspect_header = False
        return bytes(data)

    @app.post("/ipp/print")
    async def print_request(req: Request):
        started = time.perf_counter()
        # Validate credentials before reading potentially large print documents.
        claims = await asyncio.to_thread(identity, req)
        authenticated = time.perf_counter()
        owner = owner_key(claims)
        if req.headers.get("content-type", "").split(";")[0].strip().lower() != "application/ipp":
            raise HTTPException(415, "IPP data required")
        if concurrency.locked():
            raise HTTPException(503, "Printer gateway busy; the request was not submitted")
        device = monitor_key(req.headers)
        async with concurrency:
            printer_status.begin_upload()
            try:
                with camera_access.document_upload(owner, device) as begin_upload:
                    try:
                        data = await read_print(req, begin_upload)
                    except TimeoutError:
                        raise HTTPException(408, "Upload timed out before submission") from None
                    received = time.perf_counter()
                    response = await submit_ipp(req.app.state.http, data, owner, device, claims.get("exp"))
                    operation = int.from_bytes(data[2:4], "big")
                    if operation in (0x0002, 0x0005, 0x0006):
                        log.info(
                            "Print submission op=0x%04x request_bytes=%d auth_ms=%.1f receive_ms=%.1f "
                            "cups_ms=%.1f ipp_result=0x%04x",
                            operation, len(data), (authenticated - started) * 1000,
                            (received - authenticated) * 1000, (time.perf_counter() - received) * 1000,
                            int.from_bytes(response.body[2:4], "big"),
                        )
                    return response
            finally:
                printer_status.end_upload()

    async def submit_ipp(client, data, owner, device, expires):
        try:
            incoming = parse(data)
            if len(incoming.document) > MAX_DOCUMENT_BYTES:
                return Response(response_error(incoming, 0x0408, "Print document limit is 50 MB"),
                                media_type="application/ipp")
        except IPPError as exc:
            raise HTTPException(400, str(exc)) from None
        try:
            prepare_request(incoming, "localhost:631", owner=owner)
            job_id = incoming.job_id()
            if incoming.code in (0x0002, 0x0004, 0x0005):
                wake_printer(client)
            if incoming.code in JOB_OPERATIONS and not owners.owns(job_id, owner):
                return Response(response_error(incoming, 0x0406, "Job not found"), media_type="application/ipp")
        except IPPError as exc:
            return Response(response_error(incoming, 0x0400, str(exc)), media_type="application/ipp")
        try:
            if incoming.code in JOB_OPERATIONS:
                # Check the current CUPS owner as well as our ledger: a restored or
                # reset CUPS database could reuse a historical numeric job ID.
                import struct

                ownership = ipp_request(0x0009)
                ownership.replace(b"job-id", 0x21, struct.pack("!i", job_id))
                ownership.replace(b"requesting-user-name", 0x42, owner.encode())
                ownership.replace(b"requested-attributes", 0x44, b"job-originating-user-name")
                check = await client.post(config.cups_url, content=ownership.encode(), headers={"Content-Type": "application/ipp"})
                current = parse(check.content, allow_document=False)
                if check.status_code != 200 or current.code >= 0x0400 or current.values(b"job-originating-user-name") != [owner.encode()]:
                    return Response(response_error(incoming, 0x0406, "Job not found"), media_type="application/ipp")
            if incoming.code == 0x000A:
                attributes = incoming.values(b"requested-attributes", 1) or [b"all"]
                attributes = list(dict.fromkeys(attributes + [b"job-id", b"job-originating-user-name"]))
                incoming.replace(b"requested-attributes", 0x44, attributes[0])
                incoming.groups[0].attributes.extend(Attribute(0x44, b"", item) for item in attributes[1:])

            # Async pre-rasterization: when another job is already printing, pre-compile queued PDFs
            # on spare Pi 4B CPU cores into PCL3GUI2 (application/vnd.cups-raw) so the next job fires
            # immediately with zero Ghostscript/hpcups delay once the current job exits the printer.
            was_prerasterized = False
            is_pdf_doc = (
                incoming.document.startswith(b"%PDF-")
                and (
                    incoming.code == 0x0002
                    or (incoming.code == 0x0006 and incoming.values(b"last-document", 1) == [b"\x01"])
                )
            )
            if is_pdf_doc and preraster.available() and await cups_queue_busy(client):
                opts = preraster.pop_job_options(job_id, incoming)
                pcl = await preraster.render_pdf(incoming.document, opts, job_id=job_id or 0)
                if pcl is not None:
                    incoming.replace(b"document-format", 0x49, b"application/vnd.cups-raw")
                    incoming.document = pcl
                    was_prerasterized = True

            # A failed or ambiguous POST is never retried by this gateway.
            result = await client.post(
                config.cups_url, content=incoming.encode(),
                headers={"Content-Type": "application/ipp"},
            )
            if result.status_code != 200:
                raise HTTPException(502, "CUPS did not confirm the request; check the queue before retrying")
            outgoing = parse(result.content, allow_document=False)
        except (httpx.HTTPError, IPPError):
            log.warning("CUPS response uncertain operation=%s owner=%s", incoming.code, owner)
            raise HTTPException(502, "Print result is unknown; check the queue before retrying") from None
        if outgoing.code < 0x0400 and incoming.code in CREATE_OPERATIONS:
            new_id = outgoing.job_id()
            if new_id:
                owners.record(new_id, owner)
                if incoming.code == 0x0005:
                    preraster.remember_job(new_id, incoming)
                if was_prerasterized:
                    prerasterized_jobs.add(new_id)
                if config.job_camera:
                    camera_access.created(new_id, owner, device, incoming.code == 0x0002)
                    camera_access.authorize_device(owner, device, expires)
                    if device:
                        warm_camera(client, time.monotonic())
                log.info("accepted job=%s owner=%s", new_id, owner)
        if outgoing.code < 0x0400 and incoming.code == 0x0006 and was_prerasterized and job_id:
            prerasterized_jobs.add(job_id)
            if len(prerasterized_jobs) > 256:
                prerasterized_jobs.clear()
        if (config.job_camera and outgoing.code < 0x0400 and incoming.code == 0x0006
                and incoming.values(b"last-document", 1) == [b"\x01"]):
            camera_access.document_sent(job_id, owner, device)
        if incoming.code == 0x000A:
            kept = []
            for group in outgoing.groups:
                if group.tag != 2:
                    kept.append(group)
                    continue
                details = Message(outgoing.version, outgoing.code, outgoing.request_id, [group])
                job = details.job_id()
                if job and owners.owns(job, owner) and details.values(b"job-originating-user-name") == [owner.encode()]:
                    kept.append(group)
            outgoing.groups = kept
        return Response(outgoing.encode(), media_type="application/ipp", headers={"Cache-Control": "no-store"})

    return app
