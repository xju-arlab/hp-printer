"""macOS installer and per-user IPP bridge lifecycle."""

import argparse
import contextlib
import io
import json
import os
import plistlib
import shlex
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

import httpx

from . import __version__
from .agent import Routing, create_agent
from .auth import AuthError, TokenVerifier, browser_login, refresh_tokens, tls_context
from .config import (
    LOCAL_PORT,
    LOCAL_URL,
    PRINTER_NAME,
    PUBLIC_URL,
)
from .credentials import app_dir, load_tokens, save_tokens
from .lan import LAN_GATEWAY_URL, lan_transports
from .macos_keychain import delete, disallow_interaction
from .macos_status import QUEUE_NAME, read_status

LABEL = "top.icthub.printer.agent"
AGENT_DIR = Path.home() / "Library/LaunchAgents"
PLIST = AGENT_DIR / f"{LABEL}.plist"
BACKEND = app_dir() / "ICTHubPrinterBackend"
MONITOR_LABEL = "top.icthub.printer.monitor"
MONITOR_PLIST = AGENT_DIR / f"{MONITOR_LABEL}.plist"
MONITOR = app_dir() / "ICTHubPrintMonitor"


def _run(command, *, timeout=30):
    return subprocess.run(command, capture_output=True, text=True, timeout=timeout)


def _admin_lpadmin(arguments):
    command = ["/usr/sbin/lpadmin", *arguments]
    result = _run(command, timeout=180)
    if result.returncode == 0:
        return
    shell_command = shlex.join(command)
    script = "do shell script " + _apple_string(shell_command) + " with administrator privileges"
    elevated = _run(["/usr/bin/osascript", "-e", script], timeout=240)
    if elevated.returncode:
        detail = (elevated.stderr or result.stderr).strip()
        if "User canceled" in detail:
            raise RuntimeError("未获得添加系统打印机所需的权限。")
        raise RuntimeError("macOS 未能添加打印机队列，请重试或检查系统打印机设置。")


def _apple_string(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _status():
    return read_status()


def _authorize(allow_browser=True):
    tokens = None
    try:
        tokens = load_tokens()
        TokenVerifier().verify(tokens.get("access_token", ""))
    # AuthError subclasses ValueError, so it must be handled first or refresh never runs.
    except AuthError:
        try:
            tokens = refresh_tokens(tokens)
        except (AuthError, OSError, httpx.HTTPError):
            tokens = None
        else:
            # The provider may rotate the refresh token; keep the new pair even if a later step fails.
            save_tokens(tokens)
    except (OSError, ValueError, KeyError):
        tokens = None
    if tokens is None:
        if not allow_browser:
            raise AuthError("请先登录实验室账号。")
        with contextlib.redirect_stdout(io.StringIO()):
            tokens = browser_login()
    TokenVerifier().verify(tokens.get("access_token", ""))
    try:
        headers = {"Authorization": "Bearer " + tokens["access_token"]}
        route = "remote"
        with httpx.Client(timeout=20, trust_env=False, mounts=lan_transports()) as client:
            if not Routing(app_dir()).remote_only():
                try:
                    response = client.get(LAN_GATEWAY_URL + "/v1/me", headers=headers, timeout=2)
                    route = "lan"
                except httpx.TransportError:
                    pass
            if route == "remote":
                response = client.get(PUBLIC_URL + "/v1/me", headers=headers)
        if response.status_code != 200 or response.json().get("authorized") is not True:
            raise AuthError("账号暂时无法使用打印服务，请确认邮箱已验证且账号处于启用状态。")
    except httpx.HTTPError as exc:
        raise AuthError("暂时无法连接打印服务，请检查网络后重试。") from exc
    save_tokens(tokens)
    return route


def _launchctl(*arguments):
    return _run(["/bin/launchctl", *arguments], timeout=20)


def _bootstrap_gui_agent(plist: Path):
    # launchd may still be releasing the previous service immediately after bootout.
    for _ in range(20):
        result = _launchctl("bootstrap", f"gui/{os.getuid()}", str(plist))
        if result.returncode == 0:
            return True
        time.sleep(0.5)
    return False


def _wait_until_unloaded(label: str, timeout: float = 20):
    deadline = time.monotonic() + timeout
    while _launchctl("print", f"gui/{os.getuid()}/{label}").returncode == 0 and time.monotonic() < deadline:
        time.sleep(0.25)


def _agent_processes():
    command = f"{BACKEND} --agent"
    listing = _run(["/bin/ps", "-axo", "pid=,command="]).stdout
    pids = []
    for line in listing.splitlines():
        pid, _, arguments = line.strip().partition(" ")
        if pid.isdigit() and arguments.strip() == command and int(pid) != os.getpid():
            pids.append(int(pid))
    return pids


def _stop_agent_processes():
    # launchd only stops the PyInstaller bootloader it spawned. A wedged child outlives it,
    # keeps an old version spinning and can hold the IPP port, so end leftovers explicitly.
    pids = _agent_processes()
    for pid in pids:
        with contextlib.suppress(OSError):
            os.kill(pid, signal.SIGTERM)
    deadline = time.monotonic() + 5
    while pids and time.monotonic() < deadline:
        time.sleep(0.25)
        pids = _agent_processes()
    for pid in pids:
        with contextlib.suppress(OSError):
            os.kill(pid, signal.SIGKILL)


def _stop_agent():
    uid = os.getuid()
    _launchctl("bootout", f"gui/{uid}/{LABEL}")
    _launchctl("bootout", f"gui/{uid}", str(PLIST))
    _wait_until_unloaded(LABEL)
    _stop_agent_processes()
    PLIST.unlink(missing_ok=True)


def _start_agent():
    directory = app_dir()
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    directory.chmod(0o700)
    AGENT_DIR.mkdir(parents=True, exist_ok=True)
    with contextlib.suppress(OSError):
        PLIST.unlink()
    document = {
        "Label": LABEL,
        "ProgramArguments": [str(BACKEND), "--agent"],
        "RunAtLoad": True,
        "KeepAlive": True,
        "StandardOutPath": str(directory / "agent.log"),
        "StandardErrorPath": str(directory / "agent.log"),
    }
    PLIST.write_bytes(plistlib.dumps(document))
    PLIST.chmod(0o600)
    uid = os.getuid()
    _launchctl("bootout", f"gui/{uid}/{LABEL}")
    _wait_until_unloaded(LABEL)
    _stop_agent_processes()
    if not _bootstrap_gui_agent(PLIST):
        raise RuntimeError("无法启动打印后台，请重新打开安装程序。")
    _launchctl("kickstart", "-k", f"gui/{uid}/{LABEL}")
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        try:
            response = httpx.get(f"http://127.0.0.1:{LOCAL_PORT}/health", timeout=0.5, trust_env=False)
            if response.status_code == 200 and response.json().get("version") == __version__:
                return
        except (httpx.HTTPError, ValueError):
            pass
        time.sleep(0.25)
    raise RuntimeError("打印后台未能启动，请检查本机端口 18765 是否被占用。")


def _stop_monitor():
    uid = os.getuid()
    _launchctl("bootout", f"gui/{uid}/{MONITOR_LABEL}")
    _launchctl("bootout", f"gui/{uid}", str(MONITOR_PLIST))
    MONITOR_PLIST.unlink(missing_ok=True)


def _start_monitor(source: Path):
    if not source.is_file():
        raise RuntimeError("缺少打印监看组件，请重新打开完整的安装包。")
    if source.resolve() != MONITOR.resolve():
        temporary = MONITOR.with_suffix(".new")
        try:
            shutil.copy2(source, temporary)
            temporary.chmod(0o755)
            os.replace(temporary, MONITOR)
        finally:
            temporary.unlink(missing_ok=True)
    _stop_monitor()
    AGENT_DIR.mkdir(parents=True, exist_ok=True)
    document = {
        "Label": MONITOR_LABEL,
        "ProgramArguments": [str(MONITOR)],
        "LimitLoadToSessionType": "Aqua",
        "RunAtLoad": True,
        "KeepAlive": True,
        "StandardErrorPath": str(app_dir() / "monitor.log"),
    }
    MONITOR_PLIST.write_bytes(plistlib.dumps(document))
    MONITOR_PLIST.chmod(0o600)
    if not _bootstrap_gui_agent(MONITOR_PLIST):
        raise RuntimeError("无法启动打印监看后台，请在本机图形会话中重新安装。")


def _install(monitor_source):
    route = _authorize()
    _start_agent()
    base_uri = LOCAL_URL.replace("http://", "ipp://", 1)
    # Generate the IPP Everywhere PPD against the clean base URI first, then attach
    # waitjob=false&waitprinter=false so queued Job N+1 uploads and pre-rasterizes on Pi 4B
    # while Job N is physically printing.
    _admin_lpadmin([
        "-p", QUEUE_NAME, "-D", PRINTER_NAME, "-E", "-v", base_uri, "-m", "everywhere",
        "-o", "printer-error-policy=abort-job",
    ])
    _admin_lpadmin([
        "-p", QUEUE_NAME, "-v", base_uri + "?waitjob=false&waitprinter=false",
    ])
    _start_monitor(monitor_source)
    return {"stage": "installed", "route": route}


def _login():
    _authorize()
    return {"stage": "authenticated"}


def _uninstall():
    if _run(["/usr/bin/lpstat", "-v", QUEUE_NAME]).returncode == 0:
        _admin_lpadmin(["-x", QUEUE_NAME])
    _stop_agent()
    _stop_monitor()
    MONITOR.unlink(missing_ok=True)
    for name in ("monitor.key", "campus-device.key", "campus-device.json"):
        (app_dir() / name).unlink(missing_ok=True)
    delete()
    return {"stage": "uninstalled"}


def _agent():
    import uvicorn

    disallow_interaction()
    uvicorn.run(create_agent(job_camera=True), host="127.0.0.1", port=LOCAL_PORT, log_level="warning", access_log=False)


def _run_from_installed_backend(command, source):
    # Authorize and run from the same location so Keychain recognizes the installer
    # and the login agent as one program.
    if command == "install" or not BACKEND.exists():
        BACKEND.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        temporary = BACKEND.with_suffix(".new")
        try:
            shutil.copy2(source, temporary)
            temporary.chmod(0o755)
            os.replace(temporary, BACKEND)
        finally:
            temporary.unlink(missing_ok=True)
    arguments = [str(BACKEND), command]
    if command == "install":
        arguments.extend(["--monitor-source", str(source.with_name(MONITOR.name))])
    result = _run(arguments, timeout=900)
    if result.returncode != 0 or not result.stdout:
        raise RuntimeError("无法打开本机打印后台。")
    print(result.stdout.strip())


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("command", nargs="?", choices=("status", "install", "login", "uninstall"))
    parser.add_argument("--agent", action="store_true")
    parser.add_argument("--prepare-keychain", action="store_true")
    parser.add_argument("--monitor-source", type=Path)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        # Build check: sign-in must verify TLS even where the bundled OpenSSL finds no system CAs.
        certificates = tls_context().cert_store_stats()["x509_ca"]
        print(json.dumps({"ok": certificates > 0, "version": __version__, "caCertificates": certificates}))
        raise SystemExit(0 if certificates > 0 else 1)
    if args.prepare_keychain:
        try:
            load_tokens()
        except (OSError, ValueError):
            raise SystemExit(1) from None
        return
    if args.agent:
        _agent()
        return
    try:
        source = Path(sys.executable).resolve()
        if (getattr(sys, "frozen", False) and args.command in ("install", "login", "uninstall")
                and source != BACKEND.resolve()):
            _run_from_installed_backend(args.command, source)
            return
        if args.command == "status":
            result = _status()
        elif args.command == "install":
            result = _install(args.monitor_source or source.with_name(MONITOR.name))
        elif args.command == "login":
            result = _login()
        elif args.command == "uninstall":
            result = _uninstall()
        else:
            raise RuntimeError("操作未完成，请重新打开安装程序。")
        result.update({"ok": True, "version": __version__})
        print(json.dumps(result, ensure_ascii=False))
    except (AuthError, RuntimeError, OSError, httpx.HTTPError) as exc:
        print(json.dumps({"ok": False, "message": str(exc)[:1000]}, ensure_ascii=False))
    except Exception:
        print(json.dumps({"ok": False, "message": "操作未完成，请重试。"}, ensure_ascii=False))


if __name__ == "__main__":
    main()
