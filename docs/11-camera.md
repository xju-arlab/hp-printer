# USB 摄像头监看

树莓派上的 µStreamer 采集 USB 摄像头的 MJPEG 画面。监看页显示出纸口直播、打印机状态和最近一张打印尾图。页面上的「仅看尾图」可关闭当前浏览器的视频连接。直播暂不可用时，页面显示已有的尾图和拍摄时间。

## 在 Mac 或 Windows 上显示

服务在树莓派启动后，在本机终端运行以下命令。`pi4` 是现有 SSH 别名，命令需要保持运行。

```bash
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:18767:127.0.0.1:8766 pi4
```

用本机浏览器打开 [打印机监看](http://127.0.0.1:18767/)。Mac 也可以在另一个终端运行 `open http://127.0.0.1:18767/`。如果本机端口已占用，把 `-L` 里的 `18767` 和浏览器地址里的端口改为同一个空闲端口。

还没有插摄像头时，可先在开发电脑运行 `uv run --locked hp-printer camera --port 18767` 并打开同一地址，查看页面和离线提示。实机画面需要树莓派上的 µStreamer。

## 树莓派部署

将镜头对准出纸口，安装采集工具并列出摄像头节点。

```bash
sudo apt install ustreamer v4l-utils
ls -l /dev/v4l/by-id/
v4l2-ctl --device /dev/v4l/by-id/实际设备名-video-index0 --list-formats-ext
```

使用确实支持 `Video Capture` 的设备节点。通常是 `video-index0`，以 `v4l2-ctl` 返回的格式为准。摄像头没有 `by-id` 链接时，可用 `/dev/v4l/by-path/` 下对应 USB 插口的链接。在 `/etc/hp-printer/camera.env` 填入实际路径。

```ini
CAMERA_DEVICE=/dev/v4l/by-id/实际设备名-video-index0
CAMERA_FORMAT=JPEG
CAMERA_RESOLUTION=1280x720
CAMERA_FPS=5
```

µStreamer 的 `JPEG` 输入对应摄像头列出的 `MJPG`。如果设备只支持 `YUYV`，可设 `CAMERA_FORMAT=YUYV` 和 `CAMERA_RESOLUTION=640x480` 起步。采集服务把摄像头权限交给系统 `video` 组。

实验室树莓派目前接入的 Microdia / Sonix USB 2.0 摄像头（`0c45:6340`）只提供 YUYV。实测用以下配置可连续直播。5 秒的设备读帧超时也适用于首帧等待。

```ini
CAMERA_DEVICE=/dev/v4l/by-id/usb-Sonix_Technology_Co.__Ltd._USB_2.0_Camera-video-index0
CAMERA_FORMAT=YUYV
CAMERA_RESOLUTION=640x480
CAMERA_FPS=5
CAMERA_DEVICE_TIMEOUT=5
```

在 `/opt/hp-printer/current` 已部署包含 `camera` 命令的版本后，通过下列命令启用可选服务。现有打印安装脚本会照常部署网关，摄像头服务由这一步单独启用。

```bash
cd /opt/hp-printer/current
sudo install -m 0644 deploy/hp-printer-camera*.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now hp-printer-camera.service
sudo systemctl status hp-printer-camera.service hp-printer-camera-capture.service
```

两个服务分别监听树莓派的 `127.0.0.1:8766` 和 `127.0.0.1:8767`。用 SSH 控制谁可以看，监看端口仅走环回地址。需要关闭监看时运行 `sudo systemctl disable --now hp-printer-camera.service`，采集也会停止。

## 尾图行为

服务每约 3 秒只读查询 CUPS。任务报告 `completed` 后保存摄像头当前画面并替换上一次的 JPEG，取消或中止的任务跳过。一轮看到多个刚完成的任务时，拍最近的一次。摄像头临时离线会短暂重试，超过任务完成时间 30 秒则跳过，保留原有尾图。服务启动前的旧任务不会触发补拍。

尾图保存在 `/var/lib/hp-printer-camera/latest.jpg`，页面显示的是拍摄时间。CUPS 报告完成后，仍以画面或现场核对实际出纸。
