import asyncio
import struct

import httpx

from hp_printer.ipp import Attribute, Group, parse, request
from hp_printer.status import PrinterStatus


def test_active_print_defers_device_telemetry_until_cups_is_idle():
    async def scenario():
        cups_url = "http://127.0.0.1:631/printers/HP_DeskJet_4900"
        status = PrinterStatus(cups_url)
        ports = []
        queue_state = 3

        def handle(incoming):
            ports.append(incoming.url.port)
            response = request()
            response.code = 0
            response.request_id = parse(incoming.content).request_id
            state = queue_state if incoming.url.port == 631 else 3
            response.groups.append(Group(4, [
                Attribute(0x23, b"printer-state", struct.pack("!i", state)),
                Attribute(0x44, b"printer-state-reasons", b"none"),
            ]))
            return httpx.Response(200, content=response.encode())

        async with httpx.AsyncClient(transport=httpx.MockTransport(handle)) as client:
            idle = await status.get(client)
            assert idle["source"] == "device"
            assert ports == [631, 60000]

            status.checked_at = float("-inf")
            queue_state = 4
            active = await status.get(client)
            assert ports == [631, 60000, 631]
            assert active["source"] == "queue"
            assert active["state"] == "processing"
            assert active["device"]["deferred"] is True
            assert active["device"]["stale"] is True
            assert active["device"]["observedAt"] == idle["device"]["observedAt"]

            status.checked_at = float("-inf")
            queue_state = 3
            await status.get(client)
            assert ports == [631, 60000, 631, 631, 60000]

            status.checked_at = float("-inf")
            status.begin_upload()
            try:
                uploading = await status.get(client)
                assert uploading["device"]["deferred"] is True
                assert ports == [631, 60000, 631, 631, 60000, 631]
            finally:
                status.end_upload()

    asyncio.run(scenario())


def test_lan_device_url_polls_concurrently_during_printing():
    async def scenario():
        cups_url = "http://127.0.0.1:631/printers/HP_DeskJet_4900"
        lan_device = "http://192.168.5.250:631/ipp/print"
        status = PrinterStatus(cups_url, lan_device)
        hosts = []

        def handle(incoming):
            hosts.append(incoming.url.host)
            response = request()
            response.code = 0
            response.request_id = parse(incoming.content).request_id
            response.groups.append(Group(4, [
                Attribute(0x23, b"printer-state", struct.pack("!i", 4)),
                Attribute(0x44, b"printer-state-reasons", b"none"),
            ]))
            return httpx.Response(200, content=response.encode())

        async with httpx.AsyncClient(transport=httpx.MockTransport(handle)) as client:
            active = await status.get(client)
            assert hosts == ["127.0.0.1", "192.168.5.250"]
            assert active["source"] == "device"
            assert active["state"] == "processing"

    asyncio.run(scenario())
