"""Enroll only authenticated printer devices in the Pi's WireGuard address pool."""

import argparse
import asyncio
import base64
import binascii
import ipaddress
import json
import logging
import re
import socketserver
import subprocess
import time
from pathlib import Path
from tempfile import NamedTemporaryFile

log = logging.getLogger(__name__)
CAMPUS_PATH = "/v1/campus-peer"
CAMPUS_SOCKET = Path("/run/hp-printer-campus/peers.sock")


def valid_key(value):
    if not isinstance(value, str) or len(value) != 44:
        return False
    try:
        decoded = base64.b64decode(value, validate=True)
        return len(decoded) == 32 and any(decoded) and base64.b64encode(decoded).decode() == value
    except (ValueError, binascii.Error):
        return False


async def enroll_peer(socket, owner, public_key):
    reader, writer = await asyncio.open_unix_connection(str(socket), limit=1024)
    try:
        writer.write(json.dumps({"owner": owner, "public_key": public_key}).encode() + b"\n")
        await writer.drain()
        return json.loads(await reader.readline())
    finally:
        writer.close()
        await writer.wait_closed()


class PeerRegistry:
    def __init__(self, interface, endpoint, pool, state_path):
        host, port = endpoint.rsplit(":", 1)
        address = ipaddress.IPv4Address(host)
        if not address.is_private or not 1 <= int(port) <= 65535:
            raise ValueError("A private campus IPv4 endpoint is required")
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,15}", interface):
            raise ValueError("Invalid WireGuard interface")
        self.interface = interface
        self.endpoint = endpoint
        self.pool = ipaddress.IPv4Network(pool)
        if not self.pool.is_private or not 16 <= self.pool.prefixlen <= 30:
            raise ValueError("Use a dedicated private WireGuard device pool")
        self.state_path = Path(state_path)
        self.peers = json.loads(self.state_path.read_text()) if self.state_path.exists() else {}

    def _wg(self, *args):
        return subprocess.check_output(["/usr/bin/wg", *args], text=True, timeout=3).strip()

    def _live_peers(self):
        return {
            key: ips.replace(",", " ").split()
            for key, ips in (line.split("\t", 1) for line in self._wg("show", self.interface, "allowed-ips").splitlines())
        }

    def _install(self, key, address):
        self._wg("set", self.interface, "peer", key, "allowed-ips", f"{address}/32")

    def restore(self):
        if not self.peers:
            return
        live = self._live_peers()
        for key, (_, address) in self.peers.items():
            if live.get(key) != [f"{address}/32"]:
                self._install(key, address)

    def _save(self, data):
        with NamedTemporaryFile(mode="w", dir=self.state_path.parent, delete=False) as file:
            pending = Path(file.name)
            try:
                json.dump(data, file)
                file.close()
                pending.replace(self.state_path)
            finally:
                pending.unlink(missing_ok=True)

    def enroll(self, owner, key):
        if not isinstance(owner, str) or not re.fullmatch(r"icthub-[a-z0-9]+", owner) or not valid_key(key):
            return {"status": 400}
        server_key = self._wg("show", self.interface, "public-key")
        if not valid_key(server_key) or key == server_key:
            return {"status": 400}
        live = self._live_peers()
        if key in self.peers:
            current_owner, address = self.peers[key]
            if current_owner != owner:
                return {"status": 409}
        else:
            if key in live:
                return {"status": 409}
            networks = [
                ipaddress.ip_network(network)
                for peers in live.values() for network in peers if network != "(none)"
            ]
            reserved = {address for _, address in self.peers.values()}
            address = next((str(ip) for ip in self.pool.hosts() if str(ip) not in reserved
                            and not any(ip in network for network in networks)), None)
            if address is None:
                return {"status": 503}
            updated = {**self.peers, key: (owner, address)}
            self._save(updated)
            self.peers = updated
        if live.get(key) != [f"{address}/32"]:
            self._install(key, address)
        return {"status": 200, "address": address, "peer_key": server_key, "endpoint": self.endpoint}


class PeerHandler(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            self.request.settimeout(3)
            data = json.loads(self.rfile.readline(1024))
            result = self.server.registry.enroll(data["owner"], data["public_key"])
        except (ValueError, KeyError, TypeError):
            result = {"status": 400}
        except (OSError, subprocess.SubprocessError):
            log.warning("WireGuard peer provisioning unavailable")
            result = {"status": 503}
        try:
            self.wfile.write(json.dumps(result).encode() + b"\n")
        except OSError:
            pass


class PeerServer(socketserver.UnixStreamServer):
    def __init__(self, path, registry):
        self.registry = registry
        self.restore_at = time.monotonic() + 20
        super().__init__(path, PeerHandler)

    def service_actions(self):
        if time.monotonic() >= self.restore_at:
            self.restore_at = time.monotonic() + 20
            try:
                self.registry.restore()
            except (OSError, subprocess.SubprocessError):
                log.warning("WireGuard interface not ready for peer restoration")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--interface", required=True)
    parser.add_argument("--endpoint", required=True)
    parser.add_argument("--pool", default="192.168.99.128/25")
    args = parser.parse_args()
    registry = PeerRegistry(args.interface, args.endpoint, args.pool, "/var/lib/hp-printer-campus/peers.json")
    CAMPUS_SOCKET.unlink(missing_ok=True)
    with PeerServer(str(CAMPUS_SOCKET), registry) as server:
        CAMPUS_SOCKET.chmod(0o660)
        server.serve_forever()


if __name__ == "__main__":
    main()
