import asyncio
import json

import httpx
import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from hp_printer.agent import Credentials, Routing, create_agent, forward_document
from hp_printer.camera_access import CAMERA_BATCH_PATH, MONITOR_HEADER
from hp_printer.config import CUPS_UUID, LOCAL_PORT, PRINTER_PATH, PUBLIC_URL
from hp_printer.ipp import Attribute, Group, parse, request
from hp_printer.lan import LAN_GATEWAY_URL


def test_unicode_settings_preserve_remote_mode(tmp_path):
    (tmp_path / "settings.json").write_text(
        json.dumps({"printer_name": "算法实验室·惠普打印机", "remote_only": True}, ensure_ascii=False),
        encoding="utf-8",
    )
    assert Routing(tmp_path).remote_only() is True


def printer_reply(uuid):
    message = request()
    message.code = 0
    message.groups.append(Group(4, [Attribute(0x45, b"printer-uuid", uuid.encode())]))
    return httpx.Response(200, content=message.encode())


def test_lan_printer_identity_and_route_pinning(tmp_path):
    async def scenario():
        routing = Routing(tmp_path)
        async with httpx.AsyncClient(transport=httpx.MockTransport(lambda _: printer_reply(CUPS_UUID))) as client:
            assert await routing.route(client, None) == "lan"
            routing.pin(12, "remote")
            assert await routing.route(client, 12) == "remote"
            assert Routing(tmp_path).pins["12"] == "remote"
    asyncio.run(scenario())


def test_wrong_lan_device_does_not_receive_print_jobs(tmp_path):
    async def scenario():
        routing = Routing(tmp_path)
        async with httpx.AsyncClient(transport=httpx.MockTransport(lambda _: printer_reply("urn:uuid:someone-else"))) as client:
            assert await routing.route(client, None) == "remote"
    asyncio.run(scenario())


def test_agent_rejects_browser_origin_and_dns_rebinding(tmp_path):
    with TestClient(create_agent(tmp_path), base_url=f"http://127.0.0.1:{LOCAL_PORT}", client=("127.0.0.1", 12345)) as client:
        assert client.get("/health").status_code == 200
        assert client.get("/health", headers={"Origin": "https://example.test"}).status_code == 403
        assert client.get("/health", headers={"Host": "attacker.example"}).status_code == 403


def test_mac_lan_print_batches_and_status_do_not_use_public_gateway(tmp_path, monkeypatch):
    seen = []

    def lan(req):
        seen.append(req.url.path)
        if req.url.path == "/health":
            return httpx.Response(200, json={"service": "hp-printer", "jobCamera": True})
        if req.url.path == "/v1/status":
            return httpx.Response(200, json={"online": True})
        if req.url.path == CAMERA_BATCH_PATH:
            assert req.headers[MONITOR_HEADER] == key
            assert req.url.params["after"] == "123"
            return httpx.Response(200, content=b"batch", headers={"Content-Type": "application/octet-stream"})
        assert req.headers["Authorization"] == "Bearer test-account"
        assert req.headers[MONITOR_HEADER] == key
        return printer_reply(CUPS_UUID)

    def public(req):
        pytest.fail(f"unexpected public request: {req.url}")

    mock_gateway(monkeypatch, lan, public)
    with mac_agent_client(tmp_path) as client:
        key = (tmp_path / "monitor.key").read_text()
        print_request(client)
        assert client.get("/health").json()["route"] == "lan"
        assert client.get("/v1/status").json() == {"online": True, "loginRequired": False}
        assert client.get(CAMERA_BATCH_PATH).status_code == 403
        batch = client.get(CAMERA_BATCH_PATH, params={"after": 123}, headers={MONITOR_HEADER: key})
        assert batch.content == b"batch"
    assert seen == ["/health", "/ipp/print", "/v1/status", CAMERA_BATCH_PATH]


@pytest.mark.parametrize("mode", ["disabled", "unreachable", "dropped_before_upload", "unknown_print_result"])
def test_mac_lan_fallback_does_not_replay_uncertain_print_jobs(tmp_path, monkeypatch, mode):
    seen = []

    def lan(req):
        seen.append(("lan", req.url.path))
        if mode == "unreachable" or mode == "dropped_before_upload" and req.url.path == "/ipp/print":
            raise httpx.ConnectError("no LAN connection", request=req)
        if req.url.path == "/health":
            return httpx.Response(200, json={"service": "hp-printer", "jobCamera": True})
        raise httpx.ReadTimeout("print outcome is unknown", request=req)

    def public(req):
        seen.append(("public", req.url.path))
        assert req.headers["Authorization"] == "Bearer test-account"
        return printer_reply(CUPS_UUID)

    mock_gateway(monkeypatch, lan, public)
    if mode == "disabled":
        (tmp_path / "settings.json").write_text('{"remote_only": true}', encoding="utf-8")
    with mac_agent_client(tmp_path) as client:
        result = print_request(client)
        key = (tmp_path / "monitor.key").read_text()
        batch = client.get(CAMERA_BATCH_PATH, headers={MONITOR_HEADER: key})
        assert batch.status_code == 204
        assert batch.headers["X-ICTHub-Camera-Route"] == "public"
        if mode == "unknown_print_result":
            assert result >= 0x400
            assert ("public", "/ipp/print") not in seen
        else:
            assert result == 0
            assert seen.count(("public", "/ipp/print")) == 1
            assert client.get("/health").json()["route"] == "remote"
        if mode == "disabled":
            assert not any(route == "lan" for route, _ in seen)


def mock_gateway(monkeypatch, lan, public):
    async def token(self):
        return "test-account"

    monkeypatch.setattr(Credentials, "access_token", token)
    monkeypatch.setattr(
        "hp_printer.agent.lan_transports",
        lambda **_: {LAN_GATEWAY_URL: httpx.MockTransport(lan), PUBLIC_URL: httpx.MockTransport(public)},
    )


def mac_agent_client(path):
    return TestClient(create_agent(path, job_camera=True), base_url=f"http://127.0.0.1:{LOCAL_PORT}",
                      client=("127.0.0.1", 12345))


def print_request(client):
    response = client.post(PRINTER_PATH, content=request(0x0002).encode(),
                           headers={"Content-Type": "application/ipp"})
    assert response.status_code == 200
    return parse(response.content).code


def test_disconnected_cups_client_aborts_unfinished_document():
    async def scenario():
        class Connection:
            async def receive(self):
                await began.wait()
                return {"type": "http.disconnect"}

        async def transfer():
            began.set()
            try:
                await asyncio.Future()
            finally:
                aborted.set()

        began = asyncio.Event()
        aborted = asyncio.Event()
        with pytest.raises(HTTPException) as error:
            await forward_document(Connection(), transfer())
        assert error.value.status_code == 499
        assert aborted.is_set()

    asyncio.run(scenario())


def test_credentials_cache_avoids_repeated_keychain_reads(monkeypatch):
    import time

    import jwt

    reads = 0
    token = jwt.encode({"exp": time.time() + 3600}, "test-signing-secret-at-least-32-bytes", algorithm="HS256")

    def fake_load():
        nonlocal reads
        reads += 1
        return {"access_token": token}

    monkeypatch.setattr("hp_printer.agent.load_tokens", fake_load)

    async def scenario():
        creds = Credentials()
        assert await creds.access_token() == token
        assert await creds.access_token() == token
        assert reads == 1
        creds.invalidate()
        assert await creds.access_token() == token
        assert reads == 2

    asyncio.run(scenario())


def test_print_events_requires_monitor_key(tmp_path):
    with mac_agent_client(tmp_path) as client:
        assert client.get("/v1/print-events").status_code == 403


def test_revoked_refresh_token_backs_off_and_recovers_after_relogin(monkeypatch):
    import time

    import jwt

    from hp_printer.auth import RefreshRejectedError

    secret = "test-signing-secret-at-least-32-bytes"
    expired_jwt = jwt.encode({"exp": int(time.time()) - 60}, secret, algorithm="HS256")
    valid_jwt = jwt.encode({"exp": int(time.time()) + 1800}, secret, algorithm="HS256")
    stored = {"access_token": expired_jwt, "refresh_token": "revoked-rt-1"}
    refresh_calls = 0

    def fake_load():
        return dict(stored)

    def fake_refresh(tokens):
        nonlocal refresh_calls
        refresh_calls += 1
        raise RefreshRejectedError("revoked")

    monkeypatch.setattr("hp_printer.agent.load_tokens", fake_load)
    monkeypatch.setattr("hp_printer.agent.refresh_tokens", fake_refresh)

    async def scenario():
        creds = Credentials()
        with pytest.raises(RefreshRejectedError):
            await creds.access_token()
        with pytest.raises(RefreshRejectedError):
            await creds.access_token()
        assert refresh_calls == 1

        stored["access_token"] = valid_jwt
        stored["refresh_token"] = "fresh-rt-2"
        assert await creds.access_token() == valid_jwt
        assert refresh_calls == 1

    asyncio.run(scenario())


def test_rejected_refresh_token_is_rechecked_without_a_new_sign_in(monkeypatch):
    import time

    import jwt

    from hp_printer import agent
    from hp_printer.auth import RefreshRejectedError

    secret = "test-signing-secret-at-least-32-bytes"
    stored = {"access_token": jwt.encode({"exp": int(time.time()) - 60}, secret, algorithm="HS256"),
              "refresh_token": "still-valid"}
    fresh = {**stored, "access_token": jwt.encode({"exp": int(time.time()) + 1800}, secret, algorithm="HS256")}
    replies = [RefreshRejectedError("wrong verdict"), fresh]

    def fake_refresh(_):
        reply = replies.pop(0)
        if isinstance(reply, Exception):
            raise reply
        return reply

    monkeypatch.setattr(agent, "load_tokens", lambda: dict(stored))
    monkeypatch.setattr(agent, "save_tokens", lambda _: None)
    monkeypatch.setattr(agent, "refresh_tokens", fake_refresh)

    async def scenario():
        creds = Credentials()
        with pytest.raises(RefreshRejectedError):
            await creds.access_token()
        creds._rejected_at -= agent.REJECTED_REFRESH_RETRY_SECONDS
        assert await creds.access_token() == fresh["access_token"]

    asyncio.run(scenario())


@pytest.mark.parametrize(("rejected", "ipp_status", "login_required"), [
    (True, b"\x04\x03", True),
    (False, b"\x05\x02", False),
])
def test_print_only_asks_for_sign_in_when_the_token_is_rejected(tmp_path, monkeypatch, rejected, ipp_status, login_required):
    from hp_printer.auth import AuthError, RefreshRejectedError

    async def fail(_):
        raise (RefreshRejectedError if rejected else AuthError)("failed")

    monkeypatch.setattr(Credentials, "access_token", fail)
    request = (b"\x02\x00\x00\x0b\x00\x00\x00\x01\x01"
               b"\x47\x00\x12attributes-charset\x00\x05utf-8"
               b"\x48\x00\x1battributes-natural-language\x00\x02en"
               b"\x45\x00\x0bprinter-uri\x00\x2eipp://127.0.0.1:18765/printers/HP_DeskJet_4900\x03")
    with mac_agent_client(tmp_path) as client:
        reply = client.post("/printers/HP_DeskJet_4900", content=request, headers={"Content-Type": "application/ipp"})
        assert reply.status_code == 200
        assert reply.content[2:4] == ipp_status
        assert client.get("/health").json()["loginRequired"] is login_required
