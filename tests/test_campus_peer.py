import base64
import json
from dataclasses import replace

from fastapi.testclient import TestClient
from test_gateway import Verifier

from hp_printer.campus_peer import CAMPUS_PATH, PeerRegistry
from hp_printer.config import GatewayConfig
from hp_printer.gateway import create_app


def key(byte):
    return base64.b64encode(bytes([byte]) * 32).decode()


def test_enroll_does_not_reassign_other_peers_and_is_idempotent(tmp_path, monkeypatch):
    commands = []
    live = {key(2): "192.168.99.129/32"}
    server = key(3)
    device = key(4)
    registry = PeerRegistry("wg0", "10.109.69.169:41444", "192.168.99.128/25", tmp_path / "peers.json")

    def wg(*args):
        commands.append(args)
        if args == ("show", "wg0", "public-key"):
            return server
        if args == ("show", "wg0", "allowed-ips"):
            return "\n".join(f"{public}\t{address}" for public, address in live.items())
        assert args[:3] == ("set", "wg0", "peer")
        live[args[3]] = args[-1]
        return ""

    monkeypatch.setattr(registry, "_wg", wg)
    enrolled = registry.enroll("icthub-user1", device)
    assert enrolled == {"status": 200, "address": "192.168.99.130", "peer_key": server,
                        "endpoint": "10.109.69.169:41444"}
    assert registry.enroll("icthub-user1", device) == enrolled
    assert registry.enroll("icthub-user2", device) == {"status": 409}
    assert registry.enroll("icthub-user1", key(2)) == {"status": 409}
    assert sum(args[0] == "set" for args in commands) == 1
    assert json.loads(registry.state_path.read_text())[device] == ["icthub-user1", "192.168.99.130"]
    del live[device]
    registry.restore()
    assert live[device] == "192.168.99.130/32"


def test_campus_enrollment_is_authenticated(tmp_path, monkeypatch):
    calls = []

    async def enroll(socket, owner, device_key):
        calls.append((owner, device_key))
        return {"status": 200, "address": "192.168.99.129", "peer_key": key(2), "endpoint": "10.1.2.3:41444"}

    monkeypatch.setattr("hp_printer.gateway.enroll_peer", enroll)
    settings = replace(GatewayConfig(), state_dir=str(tmp_path), campus_enrollment=True)
    with TestClient(create_app(settings, verifier=Verifier())) as client:
        assert client.post(CAMPUS_PATH, json={"public_key": key(1)}).status_code == 401
        headers = {"Authorization": "Bearer user-a"}
        assert client.post(CAMPUS_PATH, json={"public_key": "bad"}, headers=headers).status_code == 400
        assert not calls
        response = client.post(CAMPUS_PATH, json={"public_key": key(1)}, headers=headers)
        assert response.json() == {"address": "192.168.99.129", "peer_key": key(2), "endpoint": "10.1.2.3:41444"}
        assert response.headers["Cache-Control"] == "no-store"
        assert calls[0][0].startswith("icthub-")
