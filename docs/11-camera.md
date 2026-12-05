# USB 摄像头监看

树莓派用 µStreamer 采集出纸口画面。Mac 打印监看窗口经过现有打印网关取回逐帧 JPEG，安装并登录后可通过同一个入口在内网和外网查看本机任务。没有合格请求持续取帧时，采集进程退出并释放 USB 摄像头。

## 本地诊断页面

服务在树莓派启动后，在本机终端运行以下命令。`pi4` 是现有 SSH 别名，命令需要保持运行。

```bash
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:18767:127.0.0.1:8766 pi4
```

用本机浏览器打开 [打印机监看](http://127.0.0.1:18767/)，查看设备状态和最近的打印尾图。Mac 也可以在另一个终端运行 `open http://127.0.0.1:18767/`。如果本机端口已占用，把 `-L` 里的 `18767` 和浏览器地址里的端口改为同一个空闲端口。

还没有插摄像头时，可先在开发电脑运行 `uv run --locked hp-printer camera --port 18767` 并打开同一地址，查看页面和离线提示。实机画面需要树莓派上的 µStreamer。

## macOS 自动弹窗

在新版 Mac 安装器中添加或修复打印机后，关闭安装器也可以自动监看。用 ⌘P 向「算法实验室·惠普打印机」提交任务，右下角会显示当前任务、北京时间、打印机状态、墨量和纸张。任务完成后窗口保留，点击右上角 × 关闭。提交多份任务时可在窗口底部切换。

在安装器里登录打印账号，浮窗即可使用启用了任务摄像头的网关。同一账号在多台电脑登录时，画面仅发给有自己活动任务的电脑。网关在成功接收打印数据后记录账号、设备和任务的对应关系，每次取帧都重查任务状态。任务结束后浮窗保留最后收到的一帧。相机暂不可用时，窗口仍继续更新打印状态和墨量。内网未登录时可以使用内网打印队列。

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

在 `/opt/hp-printer/current` 部署此版本后，先启用摄像头服务，再在 `/etc/hp-printer/config.toml` 的 `[gateway]` 段设 `job_camera = true`，重启打印网关。

```bash
cd /opt/hp-printer/current
sudo install -m 0644 deploy/hp-printer-camera.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now hp-printer-camera.service
sudo systemctl restart hp-printer.service
sudo systemctl status hp-printer-camera.service hp-printer.service
```

监看服务监听树莓派的 `127.0.0.1:8766`。收到来自打印网关的有效取帧请求后，启动 `127.0.0.1:8767` 的 µStreamer，约 5 秒无取帧请求后停止采集。摄像头服务启动时会停止旧的常驻采集单元。关闭服务时可运行 `sudo systemctl disable --now hp-printer-camera.service`。

## 尾图行为

服务每约 3 秒只读查询 CUPS。任务报告 `completed` 后，如果采集仍在运行，就保存当前画面并替换上一次 JPEG。任务取消、中止或摄像头已经休眠时，保留原有尾图。

尾图保存在 `/var/lib/hp-printer-camera/latest.jpg`，页面显示的是拍摄时间。CUPS 报告完成后，仍以画面或现场核对实际出纸。
