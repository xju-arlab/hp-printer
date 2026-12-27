import asyncio
import json
import logging
import os
import secrets
import time
from contextlib import asynccontextmanager, suppress
from pathlib import Path
from tempfile import NamedTemporaryFile

import httpx
import jwt
from fastapi import FastAPI, HTTPException, Query, Request, Response
from fastapi.responses import JSONResponse, StreamingResponse

from . import __version__
from .auth import AuthError, RefreshRejectedError, refresh_tokens
from .camera_access import (
    CAMERA_BATCH_PATH,
    CAMERA_FRAME_PATH,
    FRAME_TIME_HEADER,
    MAX_BATCH_BYTES,
    MAX_BATCH_FRAMES,
    MAX_BUFFERED_BATCH_FRAMES,
    MAX_FRAME_CURSOR,
    MONITOR_HEADER,
    PRIVATE_FRAME,
    monitor_key,
)
from .campus_client import CampusRelay
from .config import (
    CUPS_UUID,
    LAN_URL,
    LOCAL_PORT,
    MAX_DOCUMENT_BYTES,
    MAX_PRINT_REQUEST_BYTES,
    PRINTER_PATH,
    PUBLIC_URL,
)
from .credentials import app_dir, load_tokens, save_tokens
from .ipp import (
    CREATE_OPERATIONS,
    IPPError,
    parse,
    prepare_request,
    request,
    response_error,
    rewrite_response,
)
from .lan import LAN_GATEWAY_URL, lan_transports

log = logging.getLogger("hp_printer.agent")


class PacedDocument:
    """Keep bulk campus uploads fast while preventing bursts from overflowing the tunnel queue."""

    def __init__(self, data):
        self.data = memoryview(data)

    async def __aiter__(self):
        chunk_size = 32 * 1024
        for offset in range(0, len(self.data), chunk_size):
            if offset:
                await asyncio.sleep(0.003)
            yield bytes(self.data[offset : offset + chunk_size])


class PrintEvents:
    """Instant local pub/sub to wake ICTHubPrintMonitor the millisecond Cmd+P hits the bridge."""

    def __init__(self):
        self._listeners: set[asyncio.Queue[str]] = set()

    def subscribe(self) -> asyncio.Queue[str]:
        queue: asyncio.Queue[str] = asyncio.Queue(maxsize=16)
        self._listeners.add(queue)
        return queue

    def unsubscribe(self, queue: asyncio.Queue[str]):
        self._listeners.discard(queue)

    def notify(self, event: str = "print"):
        for queue in list(self._listeners):
            with suppress(asyncio.QueueFull):
                queue.put_nowait(event)


async def forward_document(req, transfer):
    """Abort a still-streaming upload when the local CUPS backend drops its connection."""
    async def wait_for_disconnect():
        while (await req.receive())["type"] != "http.disconnect":
            pass

    upload = asyncio.create_task(transfer)
    disconnect = asyncio.create_task(wait_for_disconnect())
    try:
        await asyncio.wait((upload, disconnect), return_when=asyncio.FIRST_COMPLETED)
        if upload.done():
            return upload.result()
        raise HTTPException(499, "Local print connection closed during document upload")
    finally:
        for task in (upload, disconnect):
            if not task.done():
                task.cancel()
        await asyncio.gather(upload, disconnect, return_exceptions=True)


# Recheck a rejected token now and then: a wrong verdict must not need a manual sign-in to clear.
REJECTED_REFRESH_RETRY_SECONDS = 600


class Credentials:
    def __init__(self):
        self.lock = asyncio.Lock()
        self._tokens: dict | None = None
        self._expiration: float = 0.0
        self._rejected_refresh: str | None = None
        self._rejected_at = float("-inf")

    def invalidate(self):
        self._tokens = None
        self._expiration = 0.0

    async def access_token(self):
        now = time.time()
        if self._tokens is not None and self._expiration > now + 90:
            return self._tokens["access_token"]
        async with self.lock:
            now = time.time()
            if self._tokens is not None and self._expiration > now + 90:
                return self._tokens["access_token"]
            try:
                tokens = self._tokens if self._tokens is not None else await asyncio.to_thread(load_tokens)
                # Only used to schedule refresh; gateway verifies the actual signature and policy.
                expiration = jwt.decode(tokens["access_token"], options={"verify_signature": False})["exp"]
                if expiration < now + 90:
                    # Re-read Keychain first in case the installer/user just re-authenticated.
                    fresh_stored = await asyncio.to_thread(load_tokens)
                    fresh_exp = jwt.decode(fresh_stored["access_token"], options={"verify_signature": False})["exp"]
                    if fresh_exp > expiration or fresh_stored.get("refresh_token") != tokens.get("refresh_token"):
                        tokens, expiration = fresh_stored, fresh_exp
                    if expiration < now + 90:
                        current_refresh = tokens.get("refresh_token", "")
                        if (current_refresh and current_refresh == self._rejected_refresh
                                and time.monotonic() - self._rejected_at < REJECTED_REFRESH_RETRY_SECONDS):
                            raise RefreshRejectedError("登录授权已失效，请重新运行安装包并选择登录。")
                        try:
                            tokens = await asyncio.to_thread(refresh_tokens, tokens)
                        except RefreshRejectedError:
                            self._rejected_refresh = current_refresh or None
                            self._rejected_at = time.monotonic()
                            self.invalidate()
                            raise
                        self._rejected_refresh = None
                        await asyncio.to_thread(save_tokens, tokens)
                        expiration = jwt.decode(tokens["access_token"], options={"verify_signature": False})["exp"]
                self._rejected_refresh = None
                self._tokens = tokens
                self._expiration = expiration
                return tokens["access_token"]
            except RefreshRejectedError:
                self.invalidate()
                raise
            except httpx.HTTPError as exc:
                # Transient network blip during proactive refresh: keep still-valid token if possible.
                if self._tokens is not None and self._expiration > now + 5:
                    return self._tokens["access_token"]
                raise AuthError("暂时无法连接 ICTHub 登录服务，请检查网络后重试。") from exc
            except AuthError:
                # The sign-in service is unavailable, not the sign-in itself.
                if self._tokens is not None and self._expiration > now + 5:
                    return self._tokens["access_token"]
                raise
            except (OSError, KeyError, ValueError, jwt.PyJWTError) as exc:
                self.invalidate()
                raise RefreshRejectedError("请重新运行安装包登录算法与科研实验室账号。") from exc


class Routing:
    def __init__(self, directory: Path):
        self.directory = directory
        self.lan_available = False
        self.probed_at = 0.0
        self.lock = asyncio.Lock()
        try:
            self.pins = json.loads((directory / "routes.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            self.pins = {}

    def remote_only(self):
        try:
            return json.loads((self.directory / "settings.json").read_text(encoding="utf-8")).get("remote_only", False) is True
        except (OSError, ValueError):
            return False

    async def route(self, client: httpx.AsyncClient, job_id: int | None):
        if job_id and str(job_id) in self.pins:
            return self.pins[str(job_id)]
        if self.remote_only():
            return "remote"
        async with self.lock:
            if time.monotonic() - self.probed_at > 10:
                try:
                    response = await client.post(
                        LAN_URL, content=request().encode(), headers={"Content-Type": "application/ipp"}, timeout=2,
                    )
                    info = parse(response.content, allow_document=False)
                    self.lan_available = response.status_code == 200 and info.code < 0x400 and info.values(b"printer-uuid") == [CUPS_UUID.encode()]
                except (httpx.HTTPError, IPPError):
                    self.lan_available = False
                self.probed_at = time.monotonic()
        return "lan" if self.lan_available else "remote"

    def pin(self, job_id: int, route: str):
        self.pins[str(job_id)] = route
        self.pins = dict(list(self.pins.items())[-1000:])
        temporary = self.directory / "routes.tmp"
        temporary.write_text(json.dumps(self.pins), encoding="utf-8")
        os.replace(temporary, self.directory / "routes.json")


def create_agent(directory: Path | None = None, *, job_camera=False):
    directory = directory or app_dir()
    directory.mkdir(parents=True, exist_ok=True)
    routing = Routing(directory)
    credentials = Credentials()
    semaphore = asyncio.Semaphore(2)
    status = {"route": "unknown", "loginRequired": False}
    camera_key = secrets.token_urlsafe(32) if job_camera else ""
    campus = CampusRelay(directory) if job_camera else None
    events = PrintEvents()
    lan_client = None
    lan_probed_at = float("-inf")
    lan_probe = asyncio.Lock()

    def mark_lan(client):
        nonlocal lan_client, lan_probed_at
        lan_client = client
        lan_probed_at = time.monotonic()

    async def check_lan(client, timeout):
        try:
            probe = await client.get(LAN_GATEWAY_URL + "/health", timeout=timeout)
            result = probe.json()
            if probe.status_code == 200 and result.get("service") == "hp-printer" and result.get("jobCamera") is True:
                return client
        except (httpx.HTTPError, ValueError, AttributeError):
            pass
        return None

    async def use_lan(client):
        if campus is None or routing.remote_only():
            return None
        async with lan_probe:
            if lan_client is not None and (lan_client.is_closed or time.monotonic() - lan_probed_at >= 60):
                mark_lan(None)
                return await probe_lan(client)
            if lan_client is None and time.monotonic() - lan_probed_at >= 4:
                return await probe_lan(client)
        return lan_client

    async def keep_lan_warm(client):
        if campus is None:
            return
        while True:
            await campus.ready.wait()
            if not routing.remote_only():
                async with lan_probe:
                    await probe_lan(client)
            await asyncio.sleep(35)

    async def keep_token_fresh():
        # Proactively refresh expiring OAuth tokens in the background so Cmd+P after idle/sleep
        # never stalls waiting on an auth.icthub.top token exchange.
        await asyncio.sleep(5)
        while True:
            try:
                await credentials.access_token()
                status["loginRequired"] = False
            except RefreshRejectedError:
                status["loginRequired"] = True
            except AuthError:
                pass
            await asyncio.sleep(15 if status["loginRequired"] else 60)

    async def probe_lan(client):
        candidates = [asyncio.create_task(check_lan(client, 0.65))]
        if campus.http is not None:
            candidates.append(asyncio.create_task(check_lan(campus.http, 2.5)))
        try:
            for finished in asyncio.as_completed(candidates):
                active = await finished
                if active is not None:
                    mark_lan(active)
                    return active
            mark_lan(None)
            return None
        finally:
            for candidate in candidates:
                candidate.cancel()
            await asyncio.gather(*candidates, return_exceptions=True)

    async def gateway_request(client, method, path, **kwargs):
        direct = await use_lan(client)
        if direct is not None:
            direct_options = kwargs
            content = kwargs.get("content")
            if campus is not None and direct is campus.http and isinstance(content, bytes) and len(content) >= 1024 * 1024:
                headers = {**kwargs["headers"], "Content-Length": str(len(content))}
                direct_options = {**kwargs, "content": PacedDocument(content), "headers": headers}
            try:
                return "lan", await direct.request(method, LAN_GATEWAY_URL + path, **direct_options)
            except (httpx.ConnectError, httpx.ConnectTimeout, httpx.PoolTimeout, httpx.ProxyError):
                # The upstream did not receive this request.
                mark_lan(None)
            except httpx.TransportError:
                mark_lan(None)
                if method != "GET":
                    raise  # A print may already have been submitted.
        return "remote", await client.request(method, PUBLIC_URL + path, **kwargs)

    @asynccontextmanager
    async def lifespan(app):
        if camera_key:
            with NamedTemporaryFile(dir=directory, delete=False) as key:
                pending = Path(key.name)
                try:
                    key.write(camera_key.encode())
                    key.close()
                    pending.replace(directory / "monitor.key")
                finally:
                    pending.unlink(missing_ok=True)
        mounts = lan_transports(asynchronous=True) if job_camera else None
        async with httpx.AsyncClient(
            trust_env=False,
            limits=httpx.Limits(max_connections=32, max_keepalive_connections=16, keepalive_expiry=60),
            timeout=httpx.Timeout(180, connect=10),
            mounts=mounts,
            follow_redirects=False,
        ) as client:
            app.state.http = client
            enrollment = asyncio.create_task(campus.run(client, credentials.access_token)) if campus else None
            warmer = asyncio.create_task(keep_lan_warm(client)) if campus else None
            token_keeper = asyncio.create_task(keep_token_fresh()) if job_camera else None
            try:
                yield
            finally:
                for bg in (token_keeper, warmer, enrollment):
                    if bg is not None:
                        bg.cancel()
                        with suppress(asyncio.CancelledError):
                            await bg

    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)

    @app.middleware("http")
    async def localhost_only(req: Request, call_next):
        if (
            req.client.host not in ("127.0.0.1", "::1")
            or req.headers.get("host") not in (f"127.0.0.1:{LOCAL_PORT}", f"localhost:{LOCAL_PORT}")
            or "origin" in req.headers
        ):
            return Response(status_code=403)
        return await call_next(req)

    @app.get("/health")
    def health():
        return {"service": "icthub-printer-agent", "version": __version__, **status}

    @app.get("/v1/status")
    async def device_status(req: Request):
        try:
            _, reply = await gateway_request(req.app.state.http, "GET", "/v1/status", timeout=5)
            reply.raise_for_status()
            body = reply.json()
        except (httpx.HTTPError, ValueError):
            return Response(status_code=503, headers=PRIVATE_FRAME)
        if isinstance(body, dict):
            # The monitors poll only this endpoint, so tell them when jobs wait on a lost sign-in.
            body["loginRequired"] = status["loginRequired"]
        return JSONResponse(body, headers=PRIVATE_FRAME)

    def monitor_authorized(req):
        return bool(camera_key) and secrets.compare_digest(camera_key, monitor_key(req.headers))

    @app.get("/v1/my-jobs")
    async def my_jobs(req: Request):
        if not monitor_authorized(req):
            return Response(status_code=403, headers=PRIVATE_FRAME)
        try:
            token = await credentials.access_token()
            _, reply = await gateway_request(
                req.app.state.http, "GET", "/v1/my-jobs", timeout=4,
                headers={"Authorization": "Bearer " + token},
            )
        except (httpx.HTTPError, AuthError):
            return Response(status_code=503, headers=PRIVATE_FRAME)
        return Response(reply.content, status_code=reply.status_code,
                        media_type="application/json", headers=PRIVATE_FRAME)

    @app.post("/v1/my-jobs/{job_id}/cancel")
    async def cancel_my_job(job_id: int, req: Request):
        if not monitor_authorized(req):
            return Response(status_code=403, headers=PRIVATE_FRAME)
        try:
            token = await credentials.access_token()
            _, reply = await gateway_request(
                req.app.state.http, "POST", f"/v1/my-jobs/{job_id}/cancel", timeout=5,
                headers={"Authorization": "Bearer " + token},
            )
        except (httpx.HTTPError, AuthError):
            return Response(status_code=503, headers=PRIVATE_FRAME)
        return Response(reply.content, status_code=reply.status_code,
                        media_type="application/json", headers=PRIVATE_FRAME)

    @app.get(CAMERA_FRAME_PATH)
    async def job_frame(req: Request):
        if not monitor_authorized(req):
            return Response(status_code=403, headers=PRIVATE_FRAME)
        try:
            token = await credentials.access_token()
            _, reply = await gateway_request(
                req.app.state.http, "GET", CAMERA_FRAME_PATH, timeout=5,
                headers={"Authorization": "Bearer " + token, MONITOR_HEADER: camera_key},
            )
        except (httpx.HTTPError, AuthError):
            return Response(status_code=503, headers=PRIVATE_FRAME)
        if reply.status_code != 200 or reply.headers.get("Content-Type") != "image/jpeg":
            return Response(status_code=reply.status_code if reply.status_code >= 400 else 502,
                            headers=PRIVATE_FRAME)
        captured_at = reply.headers.get(FRAME_TIME_HEADER, "")
        headers = {**PRIVATE_FRAME, FRAME_TIME_HEADER: captured_at} if captured_at else PRIVATE_FRAME
        return Response(reply.content, media_type="image/jpeg", headers=headers)

    @app.get("/v1/print-events")
    async def print_events(req: Request):
        if not monitor_authorized(req):
            return Response(status_code=403, headers=PRIVATE_FRAME)
        queue = events.subscribe()

        async def stream():
            try:
                yield b"ready\n"
                while True:
                    try:
                        item = await asyncio.wait_for(queue.get(), timeout=25)
                        yield (item + "\n").encode()
                    except TimeoutError:
                        yield b"ping\n"
            finally:
                events.unsubscribe(queue)

        return StreamingResponse(
            stream(),
            media_type="text/plain; charset=utf-8",
            headers={**PRIVATE_FRAME, "X-Accel-Buffering": "no"},
        )

    @app.get(CAMERA_BATCH_PATH)
    async def job_batch(req: Request, after: int | None = Query(None, ge=0, le=MAX_FRAME_CURSOR),
                        limit: int = Query(MAX_BATCH_FRAMES, ge=1, le=MAX_BUFFERED_BATCH_FRAMES)):
        if not monitor_authorized(req):
            return Response(status_code=403, headers=PRIVATE_FRAME)
        client = req.app.state.http
        direct = await use_lan(client)
        if direct is not None:
            params = {"limit": limit}
            if after is not None:
                params["after"] = after
            try:
                reply = await direct.get(LAN_GATEWAY_URL + CAMERA_BATCH_PATH, params=params, timeout=5,
                                         headers={MONITOR_HEADER: camera_key})
                if reply.status_code == 200 and (
                    reply.headers.get("Content-Type") != "application/octet-stream"
                    or len(reply.content) > MAX_BATCH_BYTES
                ):
                    return Response(status_code=502, headers=PRIVATE_FRAME)
                return Response(reply.content, status_code=reply.status_code,
                                media_type=reply.headers.get("Content-Type"), headers=PRIVATE_FRAME)
            except httpx.TransportError:
                mark_lan(None)
        # Let the native Mac client retain its direct HTTP/2 public connection.
        return Response(status_code=204, headers={**PRIVATE_FRAME, "X-ICTHub-Camera-Route": "public"})

    @app.get(PRINTER_PATH)
    @app.get(PRINTER_PATH.lower())
    def info():
        return Response("ICTHub IPP bridge", media_type="text/plain")

    @app.post(PRINTER_PATH)
    @app.post(PRINTER_PATH.lower())
    async def forward(req: Request):
        if req.headers.get("content-type", "").split(";")[0].strip().lower() != "application/ipp":
            raise HTTPException(415, "IPP request required")
        async with semaphore:
            body = bytearray()
            async for chunk in req.stream():
                if len(body) + len(chunk) > MAX_PRINT_REQUEST_BYTES:
                    raise HTTPException(413, "Print document limit is 50 MB")
                body.extend(chunk)
            try:
                incoming = parse(bytes(body))
                if len(incoming.document) > MAX_DOCUMENT_BYTES:
                    return Response(response_error(incoming, 0x0408, "Print document limit is 50 MB"),
                                    media_type="application/ipp")
                prepare_request(incoming, "localhost:631")
                job_id = incoming.job_id()
            except IPPError as exc:
                raise HTTPException(400, str(exc)) from None
            if incoming.code in (0x0002, 0x0004, 0x0005, 0x0006):
                events.notify("print")
            client = req.app.state.http
            # Old Mac jobs pinned to raw CUPS must stay there. New Mac jobs
            # share the authenticated job ledger on both gateway transports.
            direct_cups = (routing.pins.get(str(job_id)) == "lan") if job_camera else (
                await routing.route(client, job_id) == "lan"
            )
            headers = {"Content-Type": "application/ipp"}
            if not direct_cups:
                try:
                    headers["Authorization"] = "Bearer " + await credentials.access_token()
                    if camera_key:
                        headers[MONITOR_HEADER] = camera_key
                    status["loginRequired"] = False
                except RefreshRejectedError:
                    status["loginRequired"] = True
                    return Response(response_error(incoming, 0x0403, "Run ICTHub Printer to sign in again"),
                                    media_type="application/ipp")
                except AuthError:
                    # Nothing was submitted yet, so the spooler can safely retry this job.
                    return Response(response_error(incoming, 0x0502, "ICTHub sign-in service unavailable"),
                                    media_type="application/ipp")
            try:
                if direct_cups:
                    route, response = "lan", await client.post(LAN_URL, content=incoming.encode(), headers=headers)
                else:
                    transfer = gateway_request(
                        client, "POST", "/ipp/print", content=incoming.encode(), headers=headers,
                    )
                    route, response = await (forward_document(req, transfer) if incoming.document else transfer)
                status["route"] = route
                if response.status_code == 401:
                    credentials.invalidate()
                    status["loginRequired"] = True
                    return Response(response_error(incoming, 0x0403, "ICTHub authorization expired"), media_type="application/ipp")
                if response.status_code != 200:
                    raise httpx.HTTPError("Upstream rejected request")
                outgoing = parse(response.content, allow_document=False)
            except (httpx.HTTPError, IPPError) as exc:
                log.warning("Print backend request failed operation=%s bytes=%s (%s)",
                            incoming.code, len(body), type(exc).__name__)
                return Response(response_error(incoming, 0x0500, "Print result unknown; inspect queue before retrying"), media_type="application/ipp")
            if outgoing.code < 0x400 and incoming.code in CREATE_OPERATIONS:
                new_id = outgoing.job_id()
                if new_id:
                    routing.pin(new_id, "lan" if direct_cups else "remote")
                    log.info("accepted job=%s route=%s", new_id, route)
            rewrite_response(outgoing, f"127.0.0.1:{LOCAL_PORT}")
            return Response(outgoing.encode(), media_type="application/ipp")

    return app
