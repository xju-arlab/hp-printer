"""Read-only Mac status, with user-facing explanations separate from IPP diagnostics."""

import getpass
import json
import struct
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime

import httpx

from .config import LOCAL_PORT, LOCAL_URL
from .ipp import Attribute, IPPError, Message, parse, request

QUEUE_NAME = "icthub_hp_deskjet_4900"
QUEUE_URL = f"http://localhost:631/printers/{QUEUE_NAME}"
JOB_ATTRIBUTES = (
    "job-id", "job-name", "job-state", "job-state-reasons", "job-printer-state-message",
    "job-impressions-completed", "time-at-creation", "time-at-completed",
)


def _attributes(message, tag):
    values = {}
    for group in message.groups:
        if group.tag != tag:
            continue
        name = ""
        for attr in group.attributes:
            name = attr.name.decode(errors="replace") if attr.name else name
            if attr.tag in (0x21, 0x23) and len(attr.value) == 4:
                value = struct.unpack("!i", attr.value)[0]
            elif attr.tag == 0x22:
                value = attr.value == b"\x01"
            else:
                value = attr.value.decode(errors="replace")[:500]
            values.setdefault(name, []).append(value)
    return values


def _first(values, name, default=None):
    return values.get(name, [default])[0]


def _ipp(client, url, operation=0xB, attributes=()):
    message = request(operation, uri=url.replace("http://", "ipp://", 1))
    message.groups[0].attributes.extend(attributes)
    response = client.post(url, content=message.encode(), headers={"Content-Type": "application/ipp"})
    response.raise_for_status()
    return parse(response.content, allow_document=False)


def read_queue():
    result = {"installed": None, "readable": False, "jobsReadable": False, "jobs": []}
    try:
        with httpx.Client(timeout=3, trust_env=False) as client:
            printer = _ipp(client, QUEUE_URL)
            if printer.code == 0x406:
                return {**result, "installed": False, "readable": True}
            if printer.code >= 0x400:
                return result
            values = _attributes(printer, 4)
            result.update(installed=True, readable=True, state=_first(values, "printer-state"),
                          accepting=_first(values, "printer-is-accepting-jobs"))
            attrs = [
                Attribute(0x42, b"requesting-user-name", getpass.getuser().encode()),
                Attribute(0x22, b"my-jobs", b"\x01"),
                Attribute(0x44, b"which-jobs", b"all"),
            ]
            attrs.extend(Attribute(0x44, b"requested-attributes" if i == 0 else b"", name.encode())
                         for i, name in enumerate(JOB_ATTRIBUTES))
            # CUPS returns oldest first; a small limit would hide the latest job.
            jobs = _ipp(client, QUEUE_URL, 0xA, attrs)
            if jobs.code < 0x400:
                result["jobsReadable"] = True
                result["jobs"] = [_attributes(Message(jobs.version, jobs.code, jobs.request_id, [g]), 2)
                                  for g in jobs.groups if g.tag == 2]
    except (httpx.HTTPError, IPPError, OSError):
        pass
    return result


def read_connection():
    result = {"running": False, "connected": False, "route": "unknown", "loginRequired": False}
    try:
        with httpx.Client(timeout=httpx.Timeout(12, connect=3), trust_env=False) as client:
            health = client.get(f"http://127.0.0.1:{LOCAL_PORT}/health").json()
            if health.get("service") != "icthub-printer-agent":
                return result
            result["running"] = True
            result["route"] = health.get("route", "unknown")
            result["loginRequired"] = health.get("loginRequired") is True
            # Probe through the installed agent, which owns Keychain access and token refresh.
            # A status helper must not read the Keychain or mistake an expired access token for logout.
            reply = _ipp(client, LOCAL_URL)
            result["connected"] = reply.code < 0x400
            health = client.get(f"http://127.0.0.1:{LOCAL_PORT}/health").json()
            result["route"] = health.get("route", "unknown")
            result["loginRequired"] = health.get("loginRequired") is True
            result["ippStatus"] = hex(reply.code)
    except httpx.TimeoutException:
        result["error"] = "timeout"
    except (httpx.HTTPError, IPPError, OSError, ValueError):
        result["error"] = "unavailable"
    return result


def read_device():
    try:
        response = httpx.get(f"http://127.0.0.1:{LOCAL_PORT}/v1/status", timeout=6, trust_env=False)
        response.raise_for_status()
        data = response.json()
        # Do not present an old proxy/cache response as a current physical reading.
        observed = datetime.fromisoformat(data["checkedAt"].replace("Z", "+00:00")).timestamp()
        if not -60 <= time.time() - observed <= 90:
            return {}
        return data
    except (httpx.HTTPError, OSError, ValueError, KeyError, TypeError):
        return {}


def explain_job(values):
    state = _first(values, "job-state")
    reasons = values.get("job-state-reasons", [])
    raw = _first(values, "job-printer-state-message", "")
    pages = _first(values, "job-impressions-completed", 0)
    label, detail, level = {
        3: ("排队中", "任务已进入这台 Mac 的队列，请等待。", "info"),
        4: ("等待处理", "任务被保留，请打开打印队列查看并继续。", "warning"),
        5: ("正在发送或打印", "正在处理，请勿重复提交同一份文件。", "info"),
        6: ("任务已暂停", "请打开打印队列查看暂停原因。", "warning"),
        7: ("已取消", "这份任务已取消。", "neutral"),
        8: ("打印失败", "请打开打印队列查看原因，处理后再打印。", "error"),
        9: ("系统报告已完成", f"系统记录完成 {pages} 页。" if pages else "打印系统已结束这份任务。", "success"),
    }.get(state, ("状态暂不可读", "请稍后刷新，暂不要重复提交。", "warning"))
    if state in (3, 4, 5, 6, 8):
        evidence = " ".join(str(v) for v in reasons) + " " + str(raw).lower()
        if any(word in evidence for word in ("auth", "credentials", "sign in")):
            label, detail, level = "需要登录账号", "点击“登录账号”，完成后在打印队列中继续任务。", "warning"
        elif any(word in evidence for word in ("filter-failed", "document-format-error")):
            label, detail, level = "文件转换失败", "请在原应用中导出 PDF，再用“预览”打开并打印。", "error"
        elif any(word in evidence for word in ("connecting-to-device", "offline", "timed out")):
            detail = "正在等待连接恢复，请先检查下方连接状态，勿重复提交。"
    if state == 9 and raw:
        # Warnings on a finished job are not a failed job or an instruction to reprint.
        detail += " 附加提示保留在诊断详情中。"
    title = str(_first(values, "job-name", "未命名文件"))
    title = " ".join(title.split())[:300]
    return {"id": _first(values, "job-id", 0), "name": title, "state": state,
            "label": label, "detail": detail, "level": level,
            "createdAt": _first(values, "time-at-creation"),
            "completedAt": _first(values, "time-at-completed")}


def summarize(queue, connection, device):
    jobs = sorted((explain_job(j) for j in queue["jobs"]), key=lambda j: j["id"], reverse=True)
    active = [j for j in jobs if j["state"] in (3, 4, 5, 6)]
    physical = device.get("device", {})
    physical_fresh = physical.get("reachable") is True and physical.get("stale") is False
    reasons = {r.removesuffix("-error").removesuffix("-warning").removesuffix("-report")
               for r in physical.get("reasons", [])} if physical_fresh else set()
    server = device.get("queue", {})
    title, message, level = "可以打印", "在文档中按 ⌘P，选择“算法实验室·惠普打印机”。", "success"
    if queue["installed"] is False:
        title, message, level = "尚未添加打印机", "点击“添加打印机”完成设置。", "info"
    elif not queue["readable"]:
        title, message, level = "无法读取本机打印队列", "请稍后刷新，或打开系统打印机设置查看。", "warning"
    elif not connection["running"]:
        title, message, level = "本机打印后台未运行", "在“管理打印机”中点击“修复打印机”，重新启动后台。", "error"
    elif connection["loginRequired"]:
        title, message, level = "需要登录账号", "点击“登录账号”，登录后在打印队列中继续等待中的任务。", "warning"
    elif not connection["connected"] and connection.get("error") == "timeout":
        title, message, level = "连接检查超时", "网络响应较慢，稍后会自动重查；这不代表任务失败，请勿重复提交。", "warning"
    elif not connection["connected"]:
        title, message, level = "暂时连不上打印服务", "请检查这台 Mac 的网络后刷新；等待中的文件请勿重复提交。", "warning"
    elif queue.get("state") == 5 or queue.get("accepting") is False:
        title, message, level = "本机打印队列已暂停", "打开打印队列，点击“继续”或检查系统提示。", "warning"
    elif physical.get("reachable") is False:
        title, message, level = "暂时联系不上实验室打印机", "请现场确认打印机开机、USB 线已连接；已有任务请先保留。", "warning"
    elif "media-jam" in reasons:
        title, message, level = "打印机卡纸", "请现场清除卡纸，再按打印机上的继续按钮。", "warning"
    elif "media-empty" in reasons or (physical_fresh and physical.get("paperEmpty") is True):
        title, message, level = "打印机缺纸", "请现场放入纸张，再按打印机上的继续按钮。", "warning"
    elif reasons & {"door-open", "cover-open"}:
        title, message, level = "打印机盖未关好", "请现场关好机盖，等待任务继续。", "warning"
    elif physical_fresh and (physical.get("state") == "stopped" or physical.get("acceptingJobs") is False):
        title, message, level = "打印机已暂停", "请查看打印机面板提示，处理后继续。", "warning"
    elif server.get("reachable") is True and not server.get("stale") and (
        server.get("state") == "stopped" or server.get("acceptingJobs") is False
    ):
        title, message, level = "实验室打印队列已暂停", "请联系实验室管理员恢复队列，已有任务无需重复提交。", "warning"
    elif any(j["state"] in (4, 6) for j in active):
        held = next(j for j in active if j["state"] in (4, 6))
        title, message, level = held["label"], held["detail"], "warning"
    elif not queue["jobsReadable"]:
        title, message, level = "连接正常，任务记录暂不可读", "请稍后刷新，或打开打印队列查看。", "warning"
    elif not physical_fresh:
        title, message, level = "服务已连接，设备状态待确认", "暂时读不到打印机的实时状态，请稍后刷新。", "info"
    elif active:
        title, message, level = "正在处理你的打印任务", f"这台 Mac 有 {len(active)} 个任务等待完成，请勿重复提交。", "info"
    elif physical.get("state") == "processing":
        title, message, level = "打印机正在忙", "打印机正在处理任务，新提交的文件会依次排队。", "info"
    route = {"lan": "实验室内网", "remote": "外网 · 账号授权"}.get(connection["route"], "正在确认连接方式")
    if not connection["connected"]:
        route = "连接尚未确认"
    supplies = []
    if physical_fresh:
        ordered = sorted(
            physical.get("supplies", []),
            key=lambda s: 0 if s.get("color") == "#000000" else 1,
        )
        for supply in ordered:
            label = supply.get("levelLabel")
            if isinstance(label, str) and label.strip():
                supplies.append(f"{supply['name']} {label.strip()}")
                continue
            percent = supply.get("levelPercent")
            if isinstance(percent, int) and 0 <= percent <= 100:
                supplies.append(f"{supply['name']}约 {percent}%")
    diagnostic = {
        "connection": connection,
        "localQueue": {key: value for key, value in queue.items() if key != "jobs"},
        "recentJobs": sorted(queue["jobs"], key=lambda j: _first(j, "job-id", 0), reverse=True)[:5],
        "device": {key: physical.get(key) for key in ("reachable", "stale", "observedAt", "state", "reasons")},
    }
    return {"stage": "status", "installed": queue["installed"], **connection,
            "title": title, "message": message, "level": level, "connectionLabel": route,
            "suppliesLabel": " · ".join(supplies), "jobs": jobs[:5],
            "jobsReadable": queue["jobsReadable"], "activeCount": len(active), "checkedAt": time.time(),
            "diagnostics": json.dumps(diagnostic, ensure_ascii=False, indent=2)}


def read_status():
    with ThreadPoolExecutor(max_workers=3) as pool:
        queue = pool.submit(read_queue)
        connection = pool.submit(read_connection)
        device = pool.submit(read_device)
        return summarize(queue.result(), connection.result(), device.result())
