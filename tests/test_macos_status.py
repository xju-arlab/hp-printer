import struct
from copy import deepcopy
from datetime import UTC, datetime, timedelta

import httpx
import pytest

from hp_printer import macos_status as status
from hp_printer.ipp import Attribute, Group, parse, request


def job(job_id=28, state=9, warning="", reasons="processing-to-stop-point"):
    return {"job-id": [job_id], "job-name": ["表格.xlsx"], "job-state": [state],
            "job-state-reasons": [reasons], "job-impressions-completed": [1],
            "job-printer-state-message": [warning]}


@pytest.fixture
def healthy():
    return (
        {"installed": True, "readable": True, "jobsReadable": True,
         "state": 3, "accepting": True, "jobs": [job()]},
        {"running": True, "connected": True, "route": "remote", "loginRequired": False},
        {"device": {"reachable": True, "stale": False, "state": "idle", "reasons": ["none"],
                    "acceptingJobs": True, "paperEmpty": False, "supplies": []}},
    )


def test_completed_pdf_warning_is_not_a_failure(healthy):
    queue, connection, device = healthy
    queue["jobs"] = [job(warning="temp file (object 20 0): object has offset 0")]
    result = status.summarize(queue, connection, device)
    assert result["title"] == "可以打印"
    assert result["jobs"][0]["label"] == "系统报告已完成"
    assert result["jobs"][0]["level"] == "success"
    assert "object 20" not in result["jobs"][0]["detail"]
    assert "object 20" in result["diagnostics"]


def test_newest_job_wins_but_an_older_held_job_is_not_hidden(healthy):
    queue, connection, device = healthy
    queue["jobs"] = [job(i) for i in range(1, 29)]
    queue["jobs"][0] = job(1, 4, reasons="cups-held-for-authentication")
    result = status.summarize(queue, connection, device)
    assert result["jobs"][0]["id"] == 28
    assert len(result["jobs"]) == 5
    assert result["activeCount"] == 1
    assert result["title"] == "需要登录账号"


@pytest.mark.parametrize(("change", "title"), [
    ({"readable": False, "installed": None}, "无法读取本机打印队列"),
    ({"jobsReadable": False, "jobs": []}, "连接正常，任务记录暂不可读"),
    ({"state": 5}, "本机打印队列已暂停"),
    ({"installed": False}, "尚未添加打印机"),
])
def test_queue_failure_is_not_reported_as_empty_or_ready(healthy, change, title):
    queue, connection, device = healthy
    queue.update(change)
    assert status.summarize(queue, connection, device)["title"] == title


@pytest.mark.parametrize(("change", "title"), [
    ({"running": False, "connected": False}, "本机打印后台未运行"),
    ({"connected": False}, "暂时连不上打印服务"),
    ({"connected": False, "error": "timeout"}, "连接检查超时"),
    ({"loginRequired": True, "connected": False}, "需要登录账号"),
])
def test_healthy_public_device_does_not_hide_a_broken_mac_connection(healthy, change, title):
    queue, connection, device = healthy
    connection.update(change)
    result = status.summarize(queue, connection, device)
    assert result["title"] == title
    assert result["level"] != "success"
    assert result["connectionLabel"] == "连接尚未确认"


def test_stale_paper_and_ink_are_not_presented_as_current(healthy):
    queue, connection, device = healthy
    device["device"].update(stale=True, paperEmpty=True, reasons=["media-empty-error"],
                            supplies=[{"name": "黑色墨盒", "levelPercent": 80}])
    result = status.summarize(queue, connection, device)
    assert result["title"] == "服务已连接，设备状态待确认"
    assert result["suppliesLabel"] == ""


def test_physical_paper_empty_has_an_actionable_message(healthy):
    queue, connection, device = healthy
    device["device"].update(paperEmpty=True, reasons=["media-empty-report"])
    result = status.summarize(queue, connection, device)
    assert result["title"] == "打印机缺纸"
    assert "放入纸张" in result["message"]


def test_queue_query_reads_recent_user_jobs_without_creating_or_reprinting(monkeypatch):
    client_type = httpx.Client
    calls = []

    def handle(req):
        incoming = parse(req.content)
        calls.append(incoming.code)
        reply = request()
        reply.code = 0
        if incoming.code == 0xB:
            reply.groups.append(Group(4, [Attribute(0x23, b"printer-state", struct.pack("!i", 3))]))
        else:
            assert incoming.code == 0xA
            assert incoming.values(b"which-jobs") == [b"all"]
            assert incoming.values(b"my-jobs") == [b"\x01"]
            assert not incoming.values(b"limit")
            assert b"job-name" in incoming.values(b"requested-attributes")
            for i in range(1, 29):
                reply.groups.append(Group(2, [
                    Attribute(0x21, b"job-id", struct.pack("!i", i)),
                    Attribute(0x23, b"job-state", struct.pack("!i", 9)),
                ]))
        return httpx.Response(200, content=reply.encode())

    monkeypatch.setattr(status.httpx, "Client", lambda **kw: client_type(
        transport=httpx.MockTransport(handle), **kw))
    queue = status.read_queue()
    assert queue["jobsReadable"] is True
    assert queue["jobs"][-1]["job-id"] == [28]
    assert calls == [0xB, 0xA]


def test_connection_uses_agent_refresh_and_updated_health(monkeypatch):
    client_type = httpx.Client
    probes = []

    def handle(req):
        if req.url.path == "/health":
            return httpx.Response(200, json={"service": "icthub-printer-agent",
                                           "route": "remote" if probes else "unknown",
                                           "loginRequired": not bool(probes)})
        message = parse(req.content)
        probes.append(message.code)
        assert message.code == 0xB
        reply = request()
        reply.code = 0
        return httpx.Response(200, content=reply.encode())

    monkeypatch.setattr(status.httpx, "Client", lambda **kw: client_type(
        transport=httpx.MockTransport(handle), **kw))
    result = status.read_connection()
    assert result["connected"] is True
    assert result["loginRequired"] is False
    assert result["route"] == "remote"
    assert probes == [0xB]


def test_old_public_snapshot_is_not_live_telemetry(monkeypatch, healthy):
    data = deepcopy(healthy[2])
    data["checkedAt"] = (datetime.now(UTC) - timedelta(minutes=10)).isoformat()
    monkeypatch.setattr(status.httpx, "get", lambda *a, **kw: httpx.Response(
        200, json=data, request=httpx.Request("GET", "https://example.test")))
    assert status.read_device() == {}
