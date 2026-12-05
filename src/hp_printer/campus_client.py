"""The Mac campus relay is bundled and starts without a system VPN profile."""

import asyncio
import base64
import contextlib
import json
import sys
from pathlib import Path
from tempfile import NamedTemporaryFile

import httpx
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

from .auth import AuthError
from .config import CAMPUS_PATH, PUBLIC_URL
from .lan import LAN_GATEWAY_URL, lan_tls


def _store(path, content):
    with NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as file:
        pending = Path(file.name)
        try:
            file.write(content)
            file.close()
            pending.replace(path)
        finally:
            pending.unlink(missing_ok=True)


class CampusRelay:
    def __init__(self, directory, executable=None):
        bundle = getattr(sys, "_MEIPASS", None)
        self.executable = executable or (Path(bundle) / "ICTHubCampusRelay" if bundle else None)
        self.key_path = directory / "campus-device.key"
        self.profile_path = directory / "campus-device.json"
        self.process = None
        self.http = None
        self.ready = asyncio.Event()

    def _key(self):
        try:
            return X25519PrivateKey.from_private_bytes(base64.b64decode(self.key_path.read_text(), validate=True))
        except FileNotFoundError:
            key = X25519PrivateKey.generate()
            _store(self.key_path, base64.b64encode(key.private_bytes_raw()).decode())
            return key

    async def prepare(self, client, get_token):
        key = self._key()
        try:
            profile = json.loads(self.profile_path.read_text())
        except (FileNotFoundError, ValueError):
            token = await get_token()
            public_key = base64.b64encode(key.public_key().public_bytes_raw()).decode()
            arguments = {"json": {"public_key": public_key}, "headers": {"Authorization": "Bearer " + token}}
            try:
                reply = await client.post(LAN_GATEWAY_URL + CAMPUS_PATH, timeout=1, **arguments)
            except httpx.TransportError:
                reply = await client.post(PUBLIC_URL + CAMPUS_PATH, timeout=9, **arguments)
            reply.raise_for_status()
            profile = reply.json()
            _store(self.profile_path, json.dumps(profile))
        return {**profile, "private_key": base64.b64encode(key.private_bytes_raw()).decode()}

    async def start(self, profile):
        self.process = await asyncio.create_subprocess_exec(
            str(self.executable), stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
        self.process.stdin.write(json.dumps(profile).encode() + b"\n")
        await self.process.stdin.drain()
        port = int(await asyncio.wait_for(self.process.stdout.readline(), timeout=3))
        if not 1 <= port <= 65535:
            raise ValueError("Campus relay did not open a local socket")
        self.http = httpx.AsyncClient(
            proxy=f"http://127.0.0.1:{port}", verify=lan_tls(), trust_env=False,
            limits=httpx.Limits(max_connections=32, max_keepalive_connections=16, keepalive_expiry=60),
            timeout=httpx.Timeout(180, connect=3),
        )
        self.ready.set()

    async def run(self, client, get_token):
        if self.executable is None or not self.executable.is_file():
            return
        try:
            while True:
                try:
                    profile = await self.prepare(client, get_token)
                    await self.start(profile)
                    await self.process.wait()
                except (OSError, ValueError, httpx.HTTPError, AuthError, TimeoutError):
                    pass
                finally:
                    await self.close()
                await asyncio.sleep(20)
        finally:
            await self.close()

    async def close(self):
        self.ready.clear()
        if self.http is not None:
            http, self.http = self.http, None
            await http.aclose()
        if self.process is not None:
            child, self.process = self.process, None
            child.stdin.close()
            try:
                await asyncio.wait_for(child.wait(), timeout=2)
            except TimeoutError:
                with contextlib.suppress(ProcessLookupError):
                    child.kill()
                await child.wait()
