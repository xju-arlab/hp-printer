import os
from pathlib import Path

import httpx
import typer
import uvicorn

from . import __version__
from .config import PRINTER_PATH, GatewayConfig
from .ipp import parse, request

app = typer.Typer(help="ICTHub printer gateway and read-only diagnostics.")


@app.callback(invoke_without_command=True)
def main(version: bool = typer.Option(False, "--version", is_eager=True)):
    if version:
        typer.echo(__version__)
        raise typer.Exit()


@app.command()
def serve(config: Path | None = typer.Option(None, "--config")):
    from .gateway import create_app

    settings = GatewayConfig.load(config)
    uvicorn.run(create_app(settings), host=settings.listen, port=settings.port, access_log=False, proxy_headers=False)


@app.command()
def camera(
    state_dir: Path = typer.Option(Path(".runtime/camera")),
    port: int = typer.Option(8766, min=1, max=65535),
    on_demand: bool = typer.Option(False, "--on-demand"),
):
    """Serve the printer camera view on loopback for local or SSH access."""
    from .camera import OnDemandCapture, create_camera_app

    capture = None
    if on_demand:
        device = os.environ.get("CAMERA_DEVICE")
        if not device:
            raise typer.BadParameter("CAMERA_DEVICE is required with --on-demand")
        prepare = None
        if os.environ.get("CAMERA_FIXED_FPS") == "1":
            prepare = [os.environ.get("CAMERA_CONTROL_EXECUTABLE", "/usr/bin/v4l2-ctl"),
                       "--device", device, "--set-ctrl", "exposure_dynamic_framerate=0"]
        idle_seconds = max(3, int(os.environ.get("CAMERA_IDLE_SECONDS", "60")))
        capture = OnDemandCapture([
            os.environ.get("CAMERA_EXECUTABLE", "/usr/bin/ustreamer"),
            "--host=127.0.0.1", "--port=8767", f"--device={device}",
            f"--format={os.environ.get('CAMERA_FORMAT', 'JPEG')}",
            f"--resolution={os.environ.get('CAMERA_RESOLUTION', '1280x720')}",
            f"--desired-fps={os.environ.get('CAMERA_FPS', '5')}",
            f"--device-timeout={os.environ.get('CAMERA_DEVICE_TIMEOUT', '5')}",
            f"--quality={os.environ.get('CAMERA_JPEG_QUALITY', '72')}",
        ], prepare=prepare, idle_seconds=idle_seconds)

    uvicorn.run(create_camera_app(state_dir, capture=capture), host="127.0.0.1", port=port,
                access_log=False, proxy_headers=False)


@app.command()
def doctor():
    """Read the existing local CUPS queue; never submit a document."""
    import json

    result = httpx.post(
        "http://127.0.0.1:631" + PRINTER_PATH, content=request().encode(),
        headers={"Content-Type": "application/ipp"}, timeout=10, trust_env=False,
    )
    result.raise_for_status()
    message = parse(result.content, allow_document=False)
    typer.echo(json.dumps({"version": __version__, "ippStatus": message.code,
                          "printerName": [v.decode(errors="replace") for v in message.values(b"printer-name")],
                          "stateReasons": [v.decode(errors="replace") for v in message.values(b"printer-state-reasons")]}, ensure_ascii=False))
