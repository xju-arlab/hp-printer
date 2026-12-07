# 02 架构与封装边界

[返回主计划](README.md) · [队列与 API](03-queue-and-api.md) · [交接说明](HANDOFF.md)

> 2026-12-07 按 v1.0.3 代码重写。RC 时期的设想（ipp-usb + IPP Everywhere 队列、SQLite 投影/对账/审计服务、`services/`/`adapters/` 目录）没有按原样实现，可在 git 历史中查到原文。

## 1. 当前拓扑

```mermaid
flowchart LR
  subgraph Client[Windows / macOS 电脑]
    APP[应用 Ctrl+P / ⌘P] --> Q[系统打印队列<br/>IPP 指向本机]
    Q --> AG[打印代理 127.0.0.1:18765<br/>令牌 / 路由 / 事件]
    AG --> MON[悬浮打印监看<br/>WPF / SwiftUI]
    AG -.->|仅 macOS| RELAY[WireGuard 校园中继<br/>进程内 netstack]
  end
  AG -->|HTTPS 直连| NG[nginx 192.168.5.200:8875<br/>专用 CA]
  RELAY -->|WireGuard| NG
  AG -->|公网| CF[hp.icthub.top<br/>Cloudflare Tunnel HTTP/2]
  AG -.->|OIDC + PKCE| AK[Authentik auth.icthub.top]
  subgraph Pi[树莓派 pi4]
    NG --> GW[网关 127.0.0.1:8765<br/>FastAPI]
    CF --> GW
    GW -->|JWKS| AK
    GW --> DB[(jobs.db<br/>作业归属)]
    GW --> PR[预光栅化<br/>pdftopdf→gstoraster→hpcups]
    GW -->|IPP| CUPS[CUPS 队列 HP_DeskJet_4900<br/>hpcups PPD]
    GW --> CAM[摄像头服务 127.0.0.1:8766<br/>µStreamer 8767 按需]
    GW -.->|campus 登记| CP[campus_peer<br/>WireGuard 地址池]
    WD[watchdog / cleanup timer] -.-> CUPS
  end
  CUPS -->|socket 9100| HP[HP DeskJet 4900<br/>192.168.5.250]
  GW -.->|状态: IPP 631 / CDM HTTPS<br/>回退: USB ipp-usb :60000| HP
  WD -.->|CDM 恢复 / 校准| HP
```

打印数据路径：应用 → 系统队列 → 本机打印代理 → Pi 网关 → CUPS → `socket://192.168.5.250:9100` → 打印机。代理优先使用 `https://192.168.5.200:8875`，只信任安装包内置的 `printer-lan-ca.pem`。macOS 直连不可达时，会通过内置 WireGuard 中继访问同一地址；再不行才改走 `https://hp.icthub.top`。两条路径汇入同一个网关和作业账本。已发出的请求如果结果不确定，不会自动换路重发。

CUPS 队列由 `scripts/install-pi-printer.sh` 幂等配置：socket 后端，hpcups `hp-deskjet_4900_series` 驱动；`scripts/tune-hpcups-ppd.py` 把画质调整为 Draft/Normal/High（300/600/1200 dpi），默认彩色 `RGB`，`print-color-mode=monochrome` 走 `KGray`。光栅化和半色调都在 Pi 上完成，打印机只接收 PCL3GUI2。打印机仍连着 USB，ipp-usb 只作为状态读取的回退和恢复脚本的探测目标，不再承载打印数据。

旧版客户端会对 Pi WLAN `192.168.5.87:631` 做 CUPS 直连（`config.py` 中的 `LAN_URL`）。v1.0.x 的 Windows/macOS 代理都以 `job_camera=True` 运行，只有历史上固定到该路由的作业还会走这条路。

## 2. 单一排队权威

CUPS 仍是唯一的排队和输出权威。网关不自建调度器，也不读写 CUPS spool；所有客户端作业都以 IPP 请求提交到同一个队列。与 RC 设想不同，Windows 原生打印现在也经过 FastAPI 网关，由网关统一校验身份。

网关职责（`src/hp_printer/gateway.py`）：

- 校验 Authentik JWT（JWKS 缓存，后台定期刷新），把 `requesting-user-name` 改写为账号标识。客户端自报的用户名不可信。
- 在 `jobs.db`（SQLite WAL）记录作业 ID → 账号的归属；取消、查询等作业操作会同时核对账本和 CUPS 的 `job-originating-user-name`。
- 同时最多处理 4 个请求，超出返回 503（“未提交”）。单份文档 50 MB，超出时返回 IPP 错误。
- 预光栅化（`preraster.py`）：只在 CUPS 正忙时，把新到的 PDF 用与 CUPS 相同的滤镜链预先转成 PCL3GUI2，并以 `application/vnd.cups-raw` 提交。上一份打印完即可直接送纸。失败或超时则原样交给 CUPS。
- 上传开始即唤醒打印机、预热摄像头；按设备签发短时观看授权，供 `/v1/print-camera/frame|batch` 使用。
- `/v1/status` 公开状态（CUPS + 打印机 IPP + CDM 精确墨量/校准），`/v1/me`、`/v1/my-jobs`、`/v1/my-jobs/{id}/cancel` 需要登录。

本机代理（`agent.py`）只做转发：负责令牌续期、选择内网或公网路由、把作业固定到提交时的路由、向监看推送 `/v1/print-events`，并转发状态、作业和摄像头请求。客户端断网时，未送达的任务仍留在本机系统队列；服务端查不到并不代表客户端没有待打印文件。

## 3. 组件职责

| 组件 | 位置 / 单元 | 责任 | 不承担 |
|---|---|---|---|
| CUPS + hpcups | Pi 系统服务；`install-pi-printer.sh` 配置 | spool、排队、PDF→PCL3GUI2、socket 9100 输出 | 账号与准入 |
| 打印网关 | `gateway.py`；`hp-printer.service`，127.0.0.1:8765 | JWT 校验、作业归属、预光栅化、唤醒、状态/作业/摄像头 API | 直接写打印机、调度 |
| 预光栅化 | `preraster.py`（网关进程内） | 队列忙时并行生成 PCL，读 `/var/lib/hp-printer/HP_DeskJet_4900.ppd` | 队列空闲时的转换（交给 CUPS） |
| 状态 | `status.py` | 合并 CUPS、打印机 IPP、CDM 墨量和校准；回退到单一 USB 通道时，上传期间让出设备侧读取 | 把“完成”当作已出纸 |
| LAN HTTPS 入口 | `deploy/hp-printer-lan.nginx.conf`；`hp-printer-lan.service` | 192.168.5.200:8875 TLS 终止，50 MB 上限，转发 8765 | 鉴权（由网关负责） |
| 公网入口 | cloudflared + `deploy/cloudflared-http2.conf` | `hp.icthub.top` → 8765，HTTP/2 传输 | — |
| 摄像头 | `camera.py`、`camera_access.py`；`hp-printer-camera.service` | 127.0.0.1:8766，按需拉起 µStreamer，缓存最近帧，按授权分发 | 无授权的画面访问 |
| 校园登记 | `campus_peer.py`；`hp-printer-campus.service`；`install-campus-pi.sh` | 经认证登记设备 WireGuard 公钥，分配 192.168.99.128/25 地址，只放行到 8875 | 通用 VPN |
| 维护 | `recover-usb-printer.sh`、`auto-align-cartridge.py`、`prune-pi-releases.py`；watchdog/cleanup timer | 卡住时 CDM 软重启、换墨盒后自动校准、清理旧 release 和 CUPS 历史 | 关闭打印机休眠 |
| 本机打印代理 | `agent.py`；Windows `windows.py`，macOS `macos.py`（PyInstaller） | 127.0.0.1:18765 IPP 端点、令牌（DPAPI / 钥匙串）、路由、事件 | 自建队列 |
| macOS 校园中继 | `macos/campus-relay`（Go，wireguard-go netstack） | 只为 192.168.5.200:8875 提供 TLS CONNECT 隧道，不改系统路由 | 其他目标 |
| Windows 客户端 | `windows/ICTHubPrinter.Setup`（WPF） | 安装/注册/登录、`Add-Printer` IPP 队列、悬浮监看（任务、墨量、直播、取消、校准指引） | — |
| macOS 客户端 | `macos/*.swift`（SwiftUI） | 添加 CUPS 队列（`lpadmin`）、状态与最近任务、打印监看（同上） | — |
| CLI | `cli.py`：`serve`、`camera`、`doctor` | 启动服务、只读诊断 | 文件打印与队列管理（未实现） |

## 4. 运行与工程

- Python 3.12 + uv 单包（`src/hp_printer/`），依赖只有 FastAPI、HTTPX、PyJWT、Typer、Uvicorn。IPP 编解码自己实现（`ipp.py`），不依赖 pycups/libcups 绑定。
- Pi 部署：`install-pi.sh` 把已提交的版本解包到 `/opt/hp-printer/releases/<commit>`，执行 `uv sync --locked`，切换 `current` 软链接并重启网关。健康检查失败时回退上一版本，成功后再执行 cleanup 和 printer 两个子脚本。开发机一键部署用 `scripts/deploy-pi.sh`。
- 客户端构建：`scripts/build-windows.ps1`（PyInstaller 后台 + `dotnet publish` 自包含 WPF）、`scripts/build-macos.sh`（Go 中继 + PyInstaller 后台 + Swift 应用 → DMG）。CI 中 `checks.yml` 跑 ruff/pytest/build；`release.yml` 在 `v*` 标签上构建两端安装包，生成草稿 Release。

```text
hp-printer/
  pyproject.toml / uv.lock      包元数据与锁文件
  config.example.toml           Pi 网关配置模板
  src/hp_printer/               网关、代理、状态、摄像头、校园登记、客户端后台
  windows/ICTHubPrinter.Setup/  C# WPF 安装器与悬浮监看
  macos/                        SwiftUI 应用、打印监看、campus-relay（Go）
  deploy/                       systemd 单元、nginx、cloudflared drop-in、env 模板
  scripts/                      Pi 安装/部署/维护、客户端构建
  tests/                        pytest
  docs/                         计划、进度、实测记录
```

## 5. 权限与地址边界

- 网关只监听 loopback（`GatewayConfig.load` 强制 `127.0.0.1`），对外只经过 nginx（有线口 8875）和 Cloudflare Tunnel 两个入口，两者都要求 Bearer 令牌。CUPS 管理页面、ipp-usb 端口和摄像头 8766/8767 不对外开放。
- 打印准入来自 Authentik：已激活且邮箱已验证的账号自动获得 `hp-printer-users` 声明。网关根据令牌确定账号，不信任客户端自报的用户名，跨账号的作业查询和取消一律返回“未找到”。
- 校园对等端只能访问 `192.168.5.200:8875`（UFW 规则），登记接口需要已登录账号。
- 打印机管理员 PIN 只存放在 Pi 的 `/etc/hp-printer/printer-recovery.env`（root 600），供 CDM 恢复和校准使用，不进入仓库或日志。
