import asyncio
import struct
import time
from dataclasses import replace

import httpx
import pytest
from fastapi.testclient import TestClient

from hp_printer.auth import AuthError, owner_key
from hp_printer.camera_access import (
    CAMERA_BATCH_PATH,
    CAMERA_FRAME_PATH,
    FRAME_TIME_HEADER,
    MONITOR_HEADER,
)
from hp_printer.config import ISSUER, GatewayConfig
from hp_printer.gateway import JobOwners, create_app
from hp_printer.ipp import Attribute, Group, parse, request


class Verifier:
    def verify(self, token):
        if token not in ("user-a", "user-b"):
            raise AuthError("denied")
        return {"iss": ISSUER, "sub": token, "exp": time.time() + 60}


@pytest.fixture
def environment(tmp_path):
    calls = []
    jobs = {}

    def backend(req):
        data = parse(req.content)
        calls.append(data)
        response = request()
        response.code = 0
        if data.code in (2, 5):
            jobs[42] = data.values(b"requesting-user-name")[0]
            response.groups.append(Group(2, [Attribute(0x21, b"job-id", struct.pack("!i", 42))]))
        if data.code == 9:
            response.groups.append(Group(2, [Attribute(0x42, b"job-originating-user-name", jobs.get(42, b"other"))]))
        return httpx.Response(200, content=response.encode())

    app = create_app(replace(GatewayConfig(), state_dir=str(tmp_path)), verifier=Verifier(), transport=httpx.MockTransport(backend))
    with TestClient(app) as client:
        yield client, calls


def send(client, message, token="user-a"):
    return client.post("/ipp/print", content=message.encode(), headers={"Authorization": "Bearer " + token, "Content-Type": "application/ipp"})


def test_auth_before_upstream(environment):
    client, calls = environment
    assert client.post("/ipp/print", content=b"anything").status_code == 401
    assert send(client, request(), "invalid").status_code == 401
    assert calls == []


def test_camera_continues_after_completion_for_the_same_viewer(tmp_path, monkeypatch):
    owner = owner_key({"iss": ISSUER, "sub": "user-a"})
    device = "a" * 43
    other_device = "b" * 43
    state = 5
    captured = 0
    finish_during_batch = False
    printer_state = 3
    offset = 0
    class Clock:
        time = staticmethod(time.time)

        @staticmethod
        def monotonic():
            return time.monotonic() + offset
    monkeypatch.setattr("hp_printer.camera_access.time", Clock)
    batch_cursors = []

    def backend(req):
        nonlocal captured, state
        if req.url.path == "/job-frame":
            captured += 1
            return httpx.Response(200, content=b"camera jpeg",
                                  headers={"Content-Type": "image/jpeg", FRAME_TIME_HEADER: "123456"})
        if req.url.path == "/job-batch":
            if req.url.params.get("limit") == "1":
                return httpx.Response(204)
            batch_cursors.append((req.url.params.get("after"), req.url.params.get("limit"),
                                  float(req.url.params["since"])))
            if finish_during_batch:
                state = 9
            return httpx.Response(200, content=b"camera batch", headers={"Content-Type": "application/octet-stream"})
        incoming = parse(req.content)
        reply = request()
        reply.code = 0
        if incoming.code == 5:
            reply.groups.append(Group(2, [Attribute(0x21, b"job-id", struct.pack("!i", 42))]))
        if incoming.code == 0x000B:
            reply.groups.append(Group(4, [Attribute(0x23, b"printer-state", struct.pack("!i", printer_state))]))
        if incoming.code == 9:
            reply.groups.append(Group(2, [
                Attribute(0x42, b"job-originating-user-name", owner.encode()),
                Attribute(0x23, b"job-state", struct.pack("!i", state)),
            ]))
        return httpx.Response(200, content=reply.encode())

    def headers(device_key=device, account="user-a"):
        return {"Authorization": f"Bearer {account}", MONITOR_HEADER: device_key}

    settings = replace(GatewayConfig(), state_dir=str(tmp_path), job_camera=True)
    app = create_app(settings, verifier=Verifier(), transport=httpx.MockTransport(backend))
    with TestClient(app) as client:
        assert client.get(CAMERA_FRAME_PATH).status_code == 401
        assert client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: device}).status_code == 401
        assert client.get(CAMERA_FRAME_PATH, headers=headers()).status_code == 403

        def submit(message, device_key=device):
            result = client.post("/ipp/print", content=message.encode(),
                                 headers={**headers(device_key), "Content-Type": "application/ipp"})
            assert parse(result.content).code == 0

        submit(request(5))
        assert client.get(CAMERA_FRAME_PATH, headers=headers()).status_code == 403
        document = request(6)
        document.replace(b"job-id", 0x21, struct.pack("!i", 42))
        document.replace(b"last-document", 0x22, b"\x01")
        document.document = b"print contents"
        submit(document, other_device)
        assert client.get(CAMERA_FRAME_PATH, headers=headers()).status_code == 403
        submit(document)
        assert client.get(CAMERA_FRAME_PATH, headers=headers(other_device)).status_code == 403
        assert client.get(CAMERA_FRAME_PATH, headers=headers(device, "user-b")).status_code == 403
        assert captured == 0
        live = client.get(CAMERA_FRAME_PATH, headers=headers())
        assert live.content == b"camera jpeg"
        assert live.headers["Cache-Control"] == "no-store"
        assert live.headers[FRAME_TIME_HEADER] == "123456"

        assert client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: other_device}).status_code == 401
        assert client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: device},
                          params={"after": 123456, "limit": 48}).content == b"camera batch"
        assert batch_cursors[0][:2] == ("123456", "48")
        assert 0 <= time.monotonic() - batch_cursors[0][2] < 5
        finish_during_batch = True
        assert client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: device}).content == b"camera batch"
        assert client.get(CAMERA_FRAME_PATH, headers=headers()).content == b"camera jpeg"
        assert client.get(CAMERA_FRAME_PATH, headers=headers(other_device)).status_code == 403
        assert captured == 2

        printer_state = 4
        assert client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: device}).status_code == 403
        printer_state = 3
        assert client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: device}).status_code == 200
        offset = 91
        assert client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: device}).status_code == 403


def test_read_and_submit_identity(environment):
    client, calls = environment
    assert send(client, request()).status_code == 200
    result = send(client, request(2))
    assert parse(result.content).job_id() == 42
    assert calls[-1].values(b"requesting-user-name")[0].startswith(b"icthub-")


def test_other_users_cannot_cancel(environment):
    client, calls = environment
    send(client, request(5))
    cancel = request(8)
    cancel.replace(b"job-id", 0x21, struct.pack("!i", 42))
    rejected = parse(send(client, cancel, "user-b").content)
    assert rejected.code == 0x0406
    assert len(calls) == 1
    assert parse(send(client, cancel).content).code == 0
    assert len(calls) == 3


def test_disallowed_operation_never_forwarded(environment):
    client, calls = environment
    assert parse(send(client, request(3)).content).code == 0x0400
    assert calls == []


def test_transport_error_is_not_retried(tmp_path):
    count = 0

    def failed(req):
        nonlocal count
        count += 1
        raise httpx.ReadTimeout("response lost")

    app = create_app(replace(GatewayConfig(), state_dir=str(tmp_path)), verifier=Verifier(), transport=httpx.MockTransport(failed))
    with TestClient(app) as client:
        assert send(client, request(2)).status_code == 502
    assert count == 1


def test_upload_limit_checked_before_cups(tmp_path):
    app = create_app(replace(GatewayConfig(), state_dir=str(tmp_path), max_request_bytes=10), verifier=Verifier())
    with TestClient(app) as client:
        assert send(client, request(2)).status_code == 413


def test_reused_cups_job_id_cannot_be_cancelled(tmp_path):
    calls = []

    def backend(req):
        incoming = parse(req.content)
        calls.append(incoming.code)
        response = request()
        response.code = 0
        response.groups.append(Group(2, [Attribute(0x42, b"job-originating-user-name", b"another-owner")]))
        return httpx.Response(200, content=response.encode())

    app = create_app(replace(GatewayConfig(), state_dir=str(tmp_path)), verifier=Verifier(), transport=httpx.MockTransport(backend))
    JobOwners(tmp_path / "jobs.db").record(42, owner_key({"iss": ISSUER, "sub": "user-a"}))
    cancel = request(8)
    cancel.replace(b"job-id", 0x21, struct.pack("!i", 42))
    with TestClient(app) as client:
        assert parse(send(client, cancel).content).code == 0x0406
    assert calls == [9]


@pytest.mark.parametrize("overflow", [False, True])
def test_camera_warms_during_authorized_document_upload(tmp_path, overflow):
    async def scenario():
        owner = owner_key({"iss": ISSUER, "sub": "user-a"})
        headers = {"Authorization": "Bearer user-a", MONITOR_HEADER: "a" * 43}
        print_headers = {**headers, "Content-Type": "application/ipp"}
        gateway_has_prefix = asyncio.Event()
        finish_upload = asyncio.Event()
        private_warm_started = asyncio.Event()
        forwarded = []

        def backend(req):
            if req.url.path == "/job-batch":
                assert req.url.params.get("limit") == "1"
                private_warm_started.set()
                return httpx.Response(204)
            if req.url.path == "/job-frame":
                return httpx.Response(200, content=b"camera jpeg",
                                      headers={"Content-Type": "image/jpeg"})
            incoming = parse(req.content)
            reply = request()
            reply.code = 0
            if incoming.code == 5:
                reply.groups.append(Group(2, [Attribute(0x21, b"job-id", struct.pack("!i", 42))]))
            if incoming.code == 9:
                reply.groups.append(Group(2, [
                    Attribute(0x42, b"job-originating-user-name", owner.encode()),
                    Attribute(0x23, b"job-state", struct.pack("!i", 4)),
                ]))
            if incoming.code == 6:
                forwarded.append(incoming.document)
            return httpx.Response(200, content=reply.encode())

        settings = replace(GatewayConfig(), state_dir=str(tmp_path), job_camera=True, max_request_bytes=1024)
        app = create_app(settings, verifier=Verifier(), transport=httpx.MockTransport(backend))
        async with app.router.lifespan_context(app), httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            assert (await client.post("/ipp/print", headers=print_headers, content=request(5).encode())).status_code == 200
            assert (await client.get(CAMERA_FRAME_PATH, headers=headers)).status_code == 403
            message = request(6)
            message.replace(b"job-id", 0x21, struct.pack("!i", 42))
            message.replace(b"last-document", 0x22, b"\x01")
            message.document = b"first page bytes"

            async def document():
                encoded = message.encode()
                yield encoded[:32]
                yield encoded[32:]
                gateway_has_prefix.set()
                await finish_upload.wait()
                yield b"x" * (1024 if overflow else 256)

            upload = asyncio.create_task(client.post("/ipp/print", headers=print_headers, content=document()))
            try:
                await asyncio.wait_for(gateway_has_prefix.wait(), 2)
                await asyncio.wait_for(private_warm_started.wait(), 2)
                assert not forwarded
                assert (await client.get(CAMERA_FRAME_PATH, headers=headers)).content == b"camera jpeg"
            finally:
                finish_upload.set()
            assert (await upload).status_code == (413 if overflow else 200)
            assert bool(forwarded) is not overflow
            assert (await client.get(CAMERA_FRAME_PATH, headers=headers)).status_code == (403 if overflow else 200)

    asyncio.run(scenario())


def test_print_document_limit_excludes_ipp_attributes(environment, monkeypatch):
    client, calls = environment
    monkeypatch.setattr("hp_printer.gateway.MAX_DOCUMENT_BYTES", 32)
    message = request(2)
    message.document = b"x" * 32
    assert parse(send(client, message).content).code == 0
    assert len(calls) == 1

    message.document += b"x"
    result = parse(send(client, message).content)
    assert result.code == 0x0408
    assert len(calls) == 1
