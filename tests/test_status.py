import asyncio
import struct

import httpx

from hp_printer.ipp import Attribute, Group, parse, request
from hp_printer.status import PrinterStatus, parse_cdm_calibration, parse_cdm_supplies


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

        async def fake_cdm(host):
            assert host == "192.168.5.250"
            return {
                "K": {"levelPercent": 0},
                "CMY": {"levelPercent": 1, "channels": {"C": 1, "M": 35, "Y": 19}},
            }

        status = PrinterStatus(cups_url, lan_device, cdm_fetcher=fake_cdm)
        hosts = []

        def handle(incoming):
            hosts.append(incoming.url.host)
            response = request()
            response.code = 0
            response.request_id = parse(incoming.content).request_id
            response.groups.append(Group(4, [
                Attribute(0x23, b"printer-state", struct.pack("!i", 4)),
                Attribute(0x44, b"printer-state-reasons", b"none"),
                Attribute(0x42, b"marker-names", b"tri-color ink"),
                Attribute(0x42, b"", b"black ink"),
                Attribute(0x21, b"marker-levels", struct.pack("!i", 20)),
                Attribute(0x21, b"", struct.pack("!i", 20)),
                Attribute(0x44, b"marker-types", b"ink-cartridge"),
                Attribute(0x44, b"", b"ink-cartridge"),
                Attribute(0x42, b"marker-colors", b"#00FFFF#FF00FF#FFFF00"),
                Attribute(0x42, b"", b"#000000"),
                Attribute(0x21, b"marker-low-levels", struct.pack("!i", 2)),
                Attribute(0x21, b"", struct.pack("!i", 20)),
            ]))
            return httpx.Response(200, content=response.encode())

        async with httpx.AsyncClient(transport=httpx.MockTransport(handle)) as client:
            active = await status.get(client)
            assert hosts == ["127.0.0.1", "192.168.5.250"]
            assert active["source"] == "device"
            assert active["state"] == "processing"
            assert active["suppliesApproximate"] is False
            cmy, black = active["supplies"]
            assert cmy["levelPercent"] == 1
            assert cmy["low"] is True
            assert cmy["veryLow"] is True
            assert cmy["channels"] == {"C": 1, "M": 35, "Y": 19}
            assert cmy["levelLabel"] == "青1% · 红35% · 黄19%"
            assert black["levelPercent"] == 0
            assert black["low"] is True
            assert black["veryLow"] is True
            assert black["levelLabel"] == "余量极低"

    asyncio.run(scenario())


def test_parse_cdm_supplies_extracts_exact_cmyk_levels():
    payload = {
        "supplyStates": {
            "K": {"pctLevelRemaining": 0, "state": "veryLow"},
            "CMY": {
                "pctLevelRemaining": 1,
                "percentLifeRemainingC": 1,
                "percentLifeRemainingM": 35,
                "percentLifeRemainingY": 19,
            },
        }
    }
    parsed = parse_cdm_supplies(payload)
    assert parsed == {
        "K": {"levelPercent": 0},
        "CMY": {"levelPercent": 1, "channels": {"C": 1, "M": 35, "Y": 19}},
    }
    assert parse_cdm_supplies({}) == {}
    assert parse_cdm_supplies({"supplyStates": {"K": {"pctLevelRemaining": True}}}) == {}


def test_parse_cdm_calibration_detects_intervention_alert():
    active = parse_cdm_calibration({
        "alerts": [
            {"id": 65820, "category": "calibrationInProgress", "severity": "error"},
        ]
    })
    assert active["needed"] is True
    assert active["stage"] == "scan_sheet"
    assert "对齐" in active["title"]

    idle = parse_cdm_calibration({
        "alerts": [
            {"id": 1376503, "category": "cartridgeLow", "severity": "information"},
        ]
    })
    assert idle["needed"] is False
    assert idle["stage"] == "ready"
