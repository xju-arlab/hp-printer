import asyncio
import json
import logging
import os
import secrets
import time
from contextlib import asynccontextmanager
from pathlib import Path
from tempfile import NamedTemporaryFile

import httpx
import jwt
from fastapi import FastAPI, HTTPException, Query, Request, Response

from . import __version__
from .auth import AuthError, refresh_tokens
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
from .config import CUPS_UUID, LAN_URL, LOCAL_PORT, PRINTER_PATH, PUBLIC_URL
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


class Credentials:
    def __init__(self):
        self.lock = asyncio.Lock()

    async def access_token(self):
        async with self.lock:
            try:
                tokens = load_tokens()
                # Only used to schedule refresh; gateway verifies the actual signature and policy.
                expiration = jwt.decode(tokens["access_token"], options={"verify_signature": False})["exp"]
                if expiration < time.time() + 45:
                    tokens = await asyncio.to_thread(refresh_tokens, tokens)
                    save_tokens(tokens)
                return tokens["access_token"]
            except (OSError, KeyError, ValueError, jwt.PyJWTError, AuthError, httpx.HTTPError) as exc:
                raise AuthError("请重新运行安装包登录算法与科研实验室账号。") from exc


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
    lan_available = False
    lan_probed_at = float("-inf")
    lan_probe = asyncio.Lock()

    def mark_lan(available):
        nonlocal lan_available, lan_probed_at
        lan_available = available
        lan_probed_at = time.monotonic()

    async def use_lan(client):
        if not job_camera or routing.remote_only():
            return False
        async with lan_probe:
            if time.monotonic() - lan_probed_at >= (10 if lan_available else 5):
                try:
                    probe = await client.get(LAN_GATEWAY_URL + "/health", timeout=1.2)
                    result = probe.json()
                    mark_lan(probe.status_code == 200 and result.get("service") == "hp-printer"
                             and result.get("jobCamera") is True)
                except (httpx.HTTPError, ValueError, AttributeError):
                    mark_lan(False)
        return lan_available

    async def gateway_request(client, method, path, **kwargs):
        if await use_lan(client):
            try:
                return "lan", await client.request(method, LAN_GATEWAY_URL + path, **kwargs)
            except (httpx.ConnectError, httpx.ConnectTimeout, httpx.PoolTimeout):
                # The upstream did not receive this request.
                mark_lan(False)
            except httpx.TransportError:
                mark_lan(False)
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
        async with httpx.AsyncClient(trust_env=False, timeout=httpx.Timeout(180, connect=10),
                                     mounts=mounts, follow_redirects=False) as client:
            app.state.http = client
            yield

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
            return Response(reply.content, media_type="application/json", headers=PRIVATE_FRAME)
        except httpx.HTTPError:
            return Response(status_code=503, headers=PRIVATE_FRAME)

    def monitor_authorized(req):
        return bool(camera_key) and secrets.compare_digest(camera_key, monitor_key(req.headers))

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

    @app.get(CAMERA_BATCH_PATH)
    async def job_batch(req: Request, after: int | None = Query(None, ge=0, le=MAX_FRAME_CURSOR),
                        limit: int = Query(MAX_BATCH_FRAMES, ge=1, le=MAX_BUFFERED_BATCH_FRAMES)):
        if not monitor_authorized(req):
            return Response(status_code=403, headers=PRIVATE_FRAME)
        client = req.app.state.http
        if await use_lan(client):
            params = {"limit": limit}
            if after is not None:
                params["after"] = after
            try:
                reply = await client.get(LAN_GATEWAY_URL + CAMERA_BATCH_PATH, params=params, timeout=5,
                                         headers={MONITOR_HEADER: camera_key})
                if reply.status_code == 200 and (
                    reply.headers.get("Content-Type") != "application/octet-stream"
                    or len(reply.content) > MAX_BATCH_BYTES
                ):
                    return Response(status_code=502, headers=PRIVATE_FRAME)
                return Response(reply.content, status_code=reply.status_code,
                                media_type=reply.headers.get("Content-Type"), headers=PRIVATE_FRAME)
            except httpx.TransportError:
                mark_lan(False)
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
                if len(body) + len(chunk) > 80 * 1024 * 1024:
                    raise HTTPException(413, "Maximum print request is 80 MiB")
                body.extend(chunk)
            try:
                incoming = parse(bytes(body))
                prepare_request(incoming, "localhost:631")
                job_id = incoming.job_id()
            except IPPError as exc:
                raise HTTPException(400, str(exc)) from None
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
                except AuthError:
                    status["loginRequired"] = True
                    return Response(response_error(incoming, 0x0403, "Run ICTHub Printer to sign in again"),
                                    media_type="application/ipp")
            try:
                if direct_cups:
                    route, response = "lan", await client.post(LAN_URL, content=incoming.encode(), headers=headers)
                else:
                    route, response = await gateway_request(
                        client, "POST", "/ipp/print", content=incoming.encode(), headers=headers,
                    )
                status["route"] = route
                if response.status_code == 401:
                    status["loginRequired"] = True
                    return Response(response_error(incoming, 0x0403, "ICTHub authorization expired"), media_type="application/ipp")
                if response.status_code != 200:
                    raise httpx.HTTPError("Upstream rejected request")
                outgoing = parse(response.content, allow_document=False)
            except (httpx.HTTPError, IPPError):
                log.warning("Request outcome uncertain operation=%s", incoming.code)
                return Response(response_error(incoming, 0x0500, "Print result unknown; inspect queue before retrying"), media_type="application/ipp")
            if outgoing.code < 0x400 and incoming.code in CREATE_OPERATIONS:
                new_id = outgoing.job_id()
                if new_id:
                    routing.pin(new_id, "lan" if direct_cups else "remote")
                    log.info("accepted job=%s route=%s", new_id, route)
            rewrite_response(outgoing, f"127.0.0.1:{LOCAL_PORT}")
            return Response(outgoing.encode(), media_type="application/ipp")

    return app
