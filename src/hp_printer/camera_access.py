"""A camera grant belongs to the authenticated client that submitted the job."""

import re
import struct
import time
from contextlib import contextmanager
from dataclasses import dataclass, replace

from .ipp import Attribute, parse, request

MONITOR_HEADER = "X-ICTHub-Print-Monitor"
FRAME_TIME_HEADER = "X-ICTHub-Captured-At"
CAMERA_FRAME_PATH = "/v1/print-camera/frame"
CAMERA_BATCH_PATH = "/v1/print-camera/batch"
LOCAL_CAMERA_FRAME = "http://127.0.0.1:8766/job-frame"
LOCAL_CAMERA_BATCH = "http://127.0.0.1:8766/job-batch"
PRIVATE_FRAME = {"Cache-Control": "no-store", "Cross-Origin-Resource-Policy": "same-origin"}
MAX_FRAME_BYTES = 256 * 1024
MAX_BATCH_BYTES = 512 * 1024
MAX_BATCH_FRAMES = 24
MAX_BUFFERED_BATCH_FRAMES = 48
MAX_FRAME_CURSOR = (1 << 63) - 1
VIEW_IDLE_SECONDS = 90


def monitor_key(headers):
    value = headers.get(MONITOR_HEADER, "")
    return value if re.fullmatch(r"[a-zA-Z0-9_-]{43}", value) else ""


@dataclass(frozen=True)
class CameraJob:
    owner: str
    device: str
    expires: float
    ready_at: float | None
    uploading: bool = False


@dataclass
class CameraView:
    job: CameraJob
    expires: float
    completed: bool = False


class CameraAccess:
    def __init__(self, cups_url):
        self.cups_url = cups_url
        self.jobs = {}
        self.devices = {}
        self.latest_job = None
        self.view = None

    def authorize_device(self, owner, device, expires):
        if not device or not isinstance(expires, (int, float)):
            return
        self.devices.pop(device, None)
        self.devices[device] = (owner, min(expires, time.time() + 120))
        while len(self.devices) > 256:
            del self.devices[next(iter(self.devices))]

    def device_owner(self, device):
        session = self.devices.get(device)
        if session and session[1] > time.time():
            return session[0]
        return None

    def created(self, job_id, owner, device, ready):
        self.latest_job = job_id
        self.view = None
        if device:
            now = time.monotonic()
            self.jobs[job_id] = CameraJob(owner, device, now + 2 * 3600, now if ready else None)
            while len(self.jobs) > 256:
                del self.jobs[next(iter(self.jobs))]
        else:
            self.jobs.pop(job_id, None)

    @contextmanager
    def document_upload(self, owner, device):
        active = None

        def begin(job_id):
            nonlocal active
            job = self.jobs.get(job_id)
            if not job or (job.owner, job.device) != (owner, device) or job.ready_at is not None:
                return
            if job.expires <= time.monotonic():
                return
            warming = replace(job, ready_at=time.monotonic(), uploading=True)
            self.jobs[job_id] = warming
            active = job_id, job, warming
            return warming.ready_at

        try:
            yield begin
        finally:
            if active is not None:
                job_id, original, warming = active
                if self.jobs.get(job_id) is warming:
                    self.jobs[job_id] = original
                if self.view is not None and self.view.job is warming and not self.view.completed:
                    self.view = None

    def document_sent(self, job_id, owner, device):
        job = self.jobs.get(job_id)
        if job and (job.owner, job.device) == (owner, device) and (job.ready_at is None or job.uploading):
            committed = replace(job, ready_at=job.ready_at if job.ready_at is not None else time.monotonic(),
                                uploading=False)
            self.jobs[job_id] = committed
            if self.view is not None and self.view.job is job:
                self.view.job = committed

    async def _query(self, client, message):
        response = await client.post(self.cups_url, content=message.encode(), timeout=3,
                                     headers={"Content-Type": "application/ipp"})
        response.raise_for_status()
        return parse(response.content, allow_document=False)

    async def _completed_view_since(self, client, view):
        # A document submitted outside this gateway can also start using the physical printer.
        message = request(0x000B, self.cups_url.replace("http://", "ipp://", 1))
        message.replace(b"requested-attributes", 0x44, b"printer-state")
        current = await self._query(client, message)
        if (self.view is not view or time.monotonic() >= view.expires
                or current.code >= 0x400 or current.values(b"printer-state", 4) != [struct.pack("!i", 3)]):
            return None
        view.expires = time.monotonic() + VIEW_IDLE_SECONDS
        return view.job.ready_at

    async def view_since(self, client, owner, device):
        if not device:
            return None
        now = time.monotonic()
        view = self.view
        if view and view.completed and view.expires > now and (view.job.owner, view.job.device) == (owner, device):
            return await self._completed_view_since(client, view)

        for job_id, job in reversed(list(self.jobs.items())):
            if job.expires <= now:
                self.jobs.pop(job_id, None)
                continue
            if job.ready_at is None or (job.owner, job.device) != (owner, device):
                continue
            message = request(0x0009, self.cups_url.replace("http://", "ipp://", 1))
            message.replace(b"job-id", 0x21, struct.pack("!i", job_id))
            message.replace(b"requesting-user-name", 0x42, owner.encode())
            message.replace(b"requested-attributes", 0x44, b"job-state")
            message.groups[0].attributes.append(Attribute(0x44, b"", b"job-originating-user-name"))
            current = await self._query(client, message)
            if self.jobs.get(job_id) is not job:
                # A concurrent request may have completed the same viewing session.
                view = self.view
                if view and view.completed and view.job is job:
                    return await self._completed_view_since(client, view)
                continue
            if current.code == 0x0406:
                del self.jobs[job_id]
                continue
            if current.code >= 0x0400 or current.values(b"job-originating-user-name", 2) != [owner.encode()]:
                continue
            states = current.values(b"job-state", 2)
            if len(states) != 1 or len(states[0]) != 4:
                continue
            state = struct.unpack("!i", states[0])[0]
            if 3 <= state <= 6:
                if self.latest_job == job_id:
                    self.view = CameraView(job, time.monotonic() + VIEW_IDLE_SECONDS)
                return job.ready_at
            if state in (7, 8, 9):
                del self.jobs[job_id]
                view = self.view
                recently_viewed = view and view.job is job and view.expires > time.monotonic()
                just_submitted = time.monotonic() - job.ready_at < 5
                if state == 9 and self.latest_job == job_id and (recently_viewed or just_submitted):
                    view = CameraView(job, time.monotonic() + VIEW_IDLE_SECONDS, completed=True)
                    self.view = view
                    return await self._completed_view_since(client, view)
        return None
