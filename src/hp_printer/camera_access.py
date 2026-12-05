"""A camera grant belongs to the authenticated client that submitted the job."""

import re
import struct
import time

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


def monitor_key(headers):
    value = headers.get(MONITOR_HEADER, "")
    return value if re.fullmatch(r"[a-zA-Z0-9_-]{43}", value) else ""


class CameraAccess:
    def __init__(self, cups_url):
        self.cups_url = cups_url
        self.jobs = {}
        self.devices = {}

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
        if device:
            now = time.monotonic()
            self.jobs[job_id] = (owner, device, ready, now + 2 * 3600, now)
            while len(self.jobs) > 256:
                del self.jobs[next(iter(self.jobs))]
        else:
            self.jobs.pop(job_id, None)

    def document_sent(self, job_id, owner, device):
        entry = self.jobs.get(job_id)
        if entry and entry[:2] == (owner, device) and not entry[2]:
            self.jobs[job_id] = (*entry[:2], True, entry[3], time.monotonic())

    async def active_job_since(self, client, owner, device):
        if not device:
            return None
        now = time.monotonic()
        for job_id, grant in reversed(list(self.jobs.items())):
            if grant[3] <= now:
                self.jobs.pop(job_id, None)
                continue
            if grant[:3] != (owner, device, True):
                continue
            job = request(0x0009, self.cups_url.replace("http://", "ipp://", 1))
            job.replace(b"job-id", 0x21, struct.pack("!i", job_id))
            job.replace(b"requesting-user-name", 0x42, owner.encode())
            job.replace(b"requested-attributes", 0x44, b"job-state")
            # Supplying the actual owner protects against a CUPS job ID being reused.
            job.groups[0].attributes.append(Attribute(0x44, b"", b"job-originating-user-name"))
            response = await client.post(self.cups_url, content=job.encode(), timeout=3,
                                         headers={"Content-Type": "application/ipp"})
            response.raise_for_status()
            current = parse(response.content, allow_document=False)
            if current.code == 0x0406:
                if self.jobs.get(job_id) == grant:
                    self.jobs.pop(job_id, None)
                continue
            if current.code >= 0x0400 or current.values(b"job-originating-user-name", 2) != [owner.encode()]:
                continue
            states = current.values(b"job-state", 2)
            if len(states) != 1 or len(states[0]) != 4:
                continue
            if self.jobs.get(job_id) != grant:
                continue
            state = struct.unpack("!i", states[0])[0]
            if 3 <= state <= 6:
                return grant[4]
            if state in (7, 8, 9):
                del self.jobs[job_id]
        return None
