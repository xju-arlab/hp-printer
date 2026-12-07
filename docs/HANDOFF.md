# 新对话交接说明

[计划索引](README.md) · [进度](progress.md) · [架构](02-architecture.md) · [发布说明](release-notes.md)

> 最后核对：2026-12-07，对应代码 v1.0.3（提交 `e304608`）。下文以代码为准；`docs/` 中较早的 RC 时期文档和 `verification/` 记录是历史证据，不代表当前链路。

## 当前状态

- 最新正式版 **v1.0.3**，GitHub Release 为 Latest，附带 `ICTHubPrinterSetup.exe`、`ICTHubPrinter-macos-arm64.dmg` 及两份 `SHA256SUMS*.txt`。
- 服务端是 Python + uv（FastAPI 网关 + CUPS）；Windows 客户端为 C# WPF 安装器加悬浮打印监看；macOS 客户端为 SwiftUI 应用加打印监看。两端后台都是 PyInstaller 打包的同一套 Python 打印代理。
- 本次未核实 pi4 当前运行的提交；接手时先用 `ssh pi4` 查看 `/etc/hp-printer/release.env` 中的 `HP_PRINTER_REVISION`。

## 拓扑

```text
Windows / macOS 应用 ⌘P / Ctrl+P
  → 系统打印队列 → 本机打印代理 127.0.0.1:18765（持有 ICTHub 令牌）
      ├─ 内网/校园网：HTTPS 192.168.5.200:8875（Pi 有线口，nginx，专用 CA）
      │    └─ 仅 macOS：不可直达时经内置 WireGuard 校园中继到同一地址
      └─ 其他网络：HTTPS hp.icthub.top（Cloudflare Tunnel，HTTP/2）
  → Pi 网关 127.0.0.1:8765（JWT 校验、作业归属、预光栅化、摄像头授权）
  → CUPS 队列 HP_DeskJet_4900（hpcups PPD）
  → socket://192.168.5.250:9100 → HP DeskJet 4900（实验室实机为 Ink Advantage Ultra 4926）
```

- 树莓派：SSH 别名 `pi4`，主机 fourb，Ubuntu 24.04 arm64。有线 `192.168.5.200` 承载 HTTPS 直连入口；WLAN `192.168.5.87:631` 是 RC 时期的原始 CUPS 直连入口，新客户端已不再使用。
- 打印机：网络地址 `192.168.5.250`。CUPS 经 9100 端口直送；状态读 `http://192.168.5.250:631/ipp/print` 和 CDM HTTPS（墨量、校准）。USB + ipp-usb（`127.0.0.1:60000`）只作为状态回退和恢复脚本的探测目标。
- 账号：Authentik `auth.icthub.top`，公共客户端 `icthub-hp-printer-windows` + PKCE，Windows 与 macOS 共用。已激活且邮箱已验证的 ICTHub 账号自动获得打印准入。
- 上传上限：单份文档 50 MB（`config.py` 中的 `MAX_DOCUMENT_BYTES`，另加 1 MiB IPP 属性；nginx `client_max_body_size 50m`）。

## 组件与 systemd 单元（Pi）

| 单元 | 作用 | 安装方式 |
|---|---|---|
| `hp-printer.service` | 网关 `hp-printer serve`，监听 127.0.0.1:8765 | `scripts/install-pi.sh` |
| `hp-printer-watchdog.timer` | 每 2 分钟运行 `recover-usb-printer.sh --watchdog`；空闲时不唤醒打印机，换墨盒后自动校准 | `scripts/install-pi-printer.sh`（由 install-pi.sh 调用） |
| `hp-printer-cleanup.timer` | 每日清理旧 release；同时设置 CUPS 文档/历史保留 | `scripts/install-pi-cleanup.sh`（由 install-pi.sh 调用） |
| `hp-printer-camera.service` | 出纸口摄像头，127.0.0.1:8766，按需启动 µStreamer（8767） | 存在 `/etc/hp-printer/camera.env` 时由 install-pi-printer.sh 同步并重启 |
| `hp-printer-lan.service` | nginx 直连入口 192.168.5.200:8875 → 8765 | 手动，见 [11 摄像头 · 内网直连](11-camera.md) |
| `hp-printer-campus.service` | WireGuard 校园对等端登记（地址池 192.168.99.128/25） | 手动 `scripts/install-campus-pi.sh` |
| `cloudflared`（drop-in） | `hp.icthub.top` → 8765，强制 HTTP/2 | `deploy/cloudflared-http2.conf`，见 [11-01 恢复记录](verification/printing-recovery-20261101.md) |

网关配置在 `/etc/hp-printer/config.toml`（模板 `config.example.toml`）；生产需要 `job_camera = true`，启用校园中继时还需要 `campus_enrollment = true`。CUPS 队列由 `install-pi-printer.sh` 幂等配置：socket 后端，hpcups 驱动，`tune-hpcups-ppd.py` 调整 300/600/1200 dpi 三档画质，默认彩色 `RGB`，黑白走 `KGray`。PPD 副本放在 `/var/lib/hp-printer/`，供网关预光栅化使用。

## 发版与部署（摘自 [AGENTS.md](../AGENTS.md)）

1. 同步修改版本：`pyproject.toml`、`src/hp_printer/__init__.py`、`macos/Info.plist`、`windows/ICTHubPrinter.Setup/ICTHubPrinter.Setup.csproj`、`README.md` 下载链接、`docs/release-notes.md`，再执行 `uv lock`。
2. 本地验证：`uv sync --locked`、`uv run --locked ruff check .`、`uv run --locked pytest`、`uv build`。
3. 推送 main（`checks.yml` 运行同样的检查），确认 `release.yml` 的 `windows` 和 `macos` 两个 job 都能通过（可手动 workflow_dispatch）。
4. 打标签 `vX.Y.Z`：`release.yml` 先建草稿 Release 并上传 EXE，再上传 DMG；两个安装包和两份校验齐全后发布为 Latest。除非用户明确要求，不发单平台版本。
5. 部署到 Pi：本机已提交时运行 `scripts/deploy-pi.sh`，它通过 git bundle 推送到 `pi4`，再执行 `sudo scripts/install-pi.sh`。release 放在 `/opt/hp-printer/releases/<commit>`，`current` 软链接指向当前版本，健康检查失败时回退。`scripts/sync-pi.sh` 是旧路径：它只让 Pi 从 GitHub 拉取 main（经本机 gh 授权和 LAN 代理），之后仍要在 Pi 上执行 `install-pi.sh`。

不变量：默认彩色、黑白必须走 `KGray`；不关闭打印机休眠，只优化唤醒；不提交或输出密码、管理员 PIN、设备序列号和私钥（PIN 只放在 Pi 的 `/etc/hp-printer/printer-recovery.env`）。

## 已知问题与未验证项

- **打印机地址依赖**：CUPS 后端、状态读取和 CDM 都写死 `192.168.5.250`。需确认路由器为打印机保留了该地址。这与项目最初“不依赖打印机自身网络”的设计相反，属于后来的取舍。
- **旧直连路径**：`config.py` 的 `LAN_URL` 仍指向 `192.168.5.87:631`，现在只服务旧版客户端固定到该路由的作业。Pi WLAN 地址和 CUPS 监听是否仍有效，本次未复核。
- **手动单元**：`hp-printer-lan`、`hp-printer-campus` 和 cloudflared drop-in 不随 `install-pi.sh` 安装或更新；改动 `deploy/` 下对应文件后要手动同步。
- **平台差异**：校园 WireGuard 中继只打包进 macOS（Go，`macos/campus-relay`）。Windows 只有 HTTPS 直连和公网两条路径。
- **签名**：Windows EXE 未做代码签名，macOS DMG 未经 Apple 公证。
- **未实现**：CLI 打印/队列管理、网页上传与 DOCX 转换、LabOS 对接；原计划的 SQLite 投影、对账、审计服务未建设。
- **历史遗留**：P1 时 CUPS 响应中 `media-default`/`sides-default` 重复出现；切换到 hpcups socket 队列后未复核。`hp-printer-camera.service` 中的 `Conflicts=hp-printer-camera-capture.service` 指向一个已不在仓库中的旧单元。
- **实机验收**：Word Ctrl+P、真实校外网络、多台 Windows 客户端，以及 v1.0.x 新监看动画的跨 DPI 显示，都没有留下实机记录。软件报告“完成”不等于已出纸。

## 后续继续提示

> 先读 docs/HANDOFF.md、docs/02-architecture.md、AGENTS.md 和 docs/release-notes.md。当前为 v1.0.3：Pi 网关经 socket://192.168.5.250:9100 送打印机，客户端优先走 192.168.5.200:8875 HTTPS 直连，其次走 hp.icthub.top。改动前先用 `ssh pi4` 核对生产提交；发版按 AGENTS.md 同时发布 Windows 和 macOS，并用 scripts/deploy-pi.sh 同步 Pi。
