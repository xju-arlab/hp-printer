# USB 摄像头监看

树莓派用 µStreamer 采集出纸口画面。有授权任务时，Pi 在内存中保留最近约三秒的 JPEG。Mac 通过树莓派的内网 HTTPS 打印网关（外网经 Cloudflare Tunnel），从最后收到的帧继续请求，一次最多取回 48 张本任务中的新帧。播放器起播前短暂缓冲，随后按 24 帧/秒的节奏播放可用的新帧。安装并登录后可通过同一个入口在内网和外网查看本机任务。浮窗关闭或停止取帧后，采集进程退出并释放 USB 摄像头。

## 本地诊断页面

服务在树莓派启动后，在本机终端运行以下命令。`pi4` 是现有 SSH 别名，命令需要保持运行。

```bash
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:18767:127.0.0.1:8766 pi4
```

用本机浏览器打开 [打印机监看](http://127.0.0.1:18767/)，查看设备状态和最近的打印尾图。Mac 也可以在另一个终端运行 `open http://127.0.0.1:18767/`。如果本机端口已占用，把 `-L` 里的 `18767` 和浏览器地址里的端口改为同一个空闲端口。

还没有插摄像头时，可先在开发电脑运行 `uv run --locked hp-printer camera --port 18767` 并打开同一地址，查看页面和离线提示。实机画面需要树莓派上的 µStreamer。

## macOS 自动弹窗

在新版 Mac 安装器中登录并添加打印机。如果系统询问钥匙串访问权限，在安装流程中为打印后台选择「始终允许」。日常打印和摄像头访问复用并自动续期授权。用 ⌘P 提交任务后，右下角显示当前任务、北京时间、打印机状态、墨量和纸张。窗口在任务完成后保留完成用时，点击右上角 × 关闭。提交多份任务时，底部显示队列。可用停止按钮取消当前任务或队列里尚未完成的任务。打印后台通过本机 CUPS 与树莓派网关同步取消结果。浮窗保留当前任务，完成后自动切到下一项。首次弹窗会先等待首帧，摄像头较慢时先显示打印状态。Mac 应用的「设置」可将浮窗配色设为跟随系统、浅色或深色。

在安装器里登录打印账号，浮窗即可使用启用了任务摄像头的网关。同一账号在多台电脑登录时，画面仅发给拥有任务观看授权的电脑。网关在成功接收打印数据后记录账号、设备和任务的对应关系，并签发短时设备授权。每批 JPEG 在采集前和返回前都重查观看授权，响应设置 `Cache-Control: no-store`。任务结束后，有权限的浮窗继续接收直播，关闭浮窗后停止取帧。相机暂不可用时，窗口仍继续更新打印状态和墨量。新版 Mac 在内网和外网都使用安装时授权的账号。Windows 原有的局域网直连打印方式继续可用。

## 内网直连

Mac 自动检测树莓派有线地址 `192.168.5.200:8875`。只要当前网络能路由到这个地址并通过 HTTPS 校验，打印、设备状态和任务直播都走直连。这也适用于可访问树莓派的校园网和 VPN。直连不可达时，客户端使用原有公网入口。两条路径汇入同一个打印网关，已经提交的任务可在换网后继续访问。同一份打印请求在结果不确定时不会自动重发。登录和令牌续期仍与 ICTHub 账号服务通信。

直连入口仅绑定树莓派有线地址。来源由网络路由决定，打印网关会继续校验账号及每个设备的任务授权。Mac 只信任安装包内的专用 CA，账号令牌与文档通过 TLS 发送。不要把明文网关或摄像头的端口暴露给内网。

在 Pi 上将发行版提供的 nginx 软件包解包到 `/opt/hp-printer/lan-runtime`，无需启动默认站点。把与 `src/hp_printer/printer-lan-ca.pem` 匹配、带 IP SAN `192.168.5.200` 的服务器证书和私钥放到 `/etc/hp-printer/lan/server.pem` 与 `server.key`。目录和私钥只允许 root 及打印服务的 `hp-printer` 组访问。保管好签发 CA 的私钥。更新服务器证书时可继续使用同一 CA，无需重新安装客户端。

```bash
sudo install -m 0644 deploy/hp-printer-lan.nginx.conf /etc/hp-printer/lan/nginx.conf
sudo install -m 0644 deploy/hp-printer-lan.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now hp-printer-lan.service
curl --cacert src/hp_printer/printer-lan-ca.pem https://192.168.5.200:8875/health
```

如果 Pi 启用了 UFW，允许可路由客户端访问这个 HTTPS 地址。规则限定目标 IP 和端口。

```bash
sudo ufw allow proto tcp from any to 192.168.5.200 port 8875 comment 'ICTHub printer HTTPS direct'
```

### 无需单独安装 VPN 的校园网接入

Mac DMG 内含校园网接入组件。安装时登录 ICTHub 账号，应用会通过受认证的网关登记本机公钥。直接能访问树莓派时使用 HTTPS 直连；校园网可以通过实验室路由器的 WireGuard UDP 入口接入。此组件仅代理打印机这个 HTTPS 地址，不修改 Mac 的默认路由，也不需要其他项目、Homebrew 或独立 VPN 客户端。

树莓派部署打印网关和 HTTPS 入口后，安装系统 WireGuard 工具。将校园网可达的 UDP 入口转发到树莓派，然后运行项目安装脚本。下面的地址和端口是当前实验室入口。

```bash
sudo apt install wireguard-tools
sudo ./scripts/install-campus-pi.sh 10.109.69.169:41444
```

如果树莓派已有可用系统 WireGuard 接口，可以把接口名传作最后一个参数。例如当前环境使用 `wg0`。安装脚本管理打印项目的设备登记服务，分配独立的打印客户端地址池。首次登录和登记设备使用控制接口，打印文件和直播根据网络可达性自动选路。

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
CAMERA_RESOLUTION=320x240
CAMERA_FPS=30
CAMERA_DEVICE_TIMEOUT=5
CAMERA_FIXED_FPS=1
CAMERA_JPEG_QUALITY=60
```

`CAMERA_FIXED_FPS=1` 在唤醒摄像头前关闭该机型的低光自动降帧。需要较长曝光时可将它设为 `0`。

在 `/opt/hp-printer/current` 部署此版本后，先启用摄像头服务，再在 `/etc/hp-printer/config.toml` 的 `[gateway]` 段设 `job_camera = true`，重启打印网关。

```bash
cd /opt/hp-printer/current
sudo install -m 0644 deploy/hp-printer-camera.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now hp-printer-camera.service
sudo systemctl restart hp-printer.service
sudo systemctl status hp-printer-camera.service hp-printer.service
```

监看服务监听树莓派的 `127.0.0.1:8766`。收到来自打印网关的有效取帧请求后，启动 `127.0.0.1:8767` 的 µStreamer，等待约 3 秒仍没有取帧请求后停止采集。摄像头服务启动时会停止旧的常驻采集单元。关闭服务时可运行 `sudo systemctl disable --now hp-printer-camera.service`。

## 尾图行为

服务每约 3 秒只读查询 CUPS。任务报告 `completed` 后，如果采集仍在运行，就保存当前画面并替换上一次 JPEG。任务取消、中止或摄像头已经休眠时，保留原有尾图。

尾图保存在 `/var/lib/hp-printer-camera/latest.jpg`，页面显示的是拍摄时间。CUPS 报告完成后，仍以画面或现场核对实际出纸。

## 大文件与打印暂存

单份文档上限为 50 MB。校园网接入组件对大文件分段发送，给直播请求留出带宽。Mac 的打印队列成功提交文档后，网关收到属于同一设备的文档开头就能启动摄像头。浮窗在首帧就绪后显示直播。如果没有画面，超时后只展示任务状态，画面恢复时自动展开。

树莓派作为专用打印设备时，安装器配置 CUPS 在任务结束一小时后释放文档暂存，保留七天任务记录，未传完的多文档任务最多等十分钟。每天清理两周前的旧部署，保留当前版本、最近三份部署和配置仍引用的摄像头运行目录。手工升级可用 `sudo ./scripts/install-pi-cleanup.sh` 启用这些设置。
