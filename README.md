# hp-printer

[![Release](https://img.shields.io/github/v/release/xju-arlab/hp-printer?style=flat-square&logo=github&label=release)](https://github.com/xju-arlab/hp-printer/releases/latest)
[![Checks](https://github.com/xju-arlab/hp-printer/actions/workflows/checks.yml/badge.svg?branch=main)](https://github.com/xju-arlab/hp-printer/actions/workflows/checks.yml)
![Python](https://img.shields.io/badge/Python-3.12-3776AB?style=flat-square&logo=python&logoColor=white)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20macOS-586069?style=flat-square)

**算法与科研实验室打印服务**。树莓派 4B 通过 USB 连接 HP DeskJet 4900，为 Windows 和 macOS 提供内网与公网打印。

## 下载与使用

**[Windows 下载](https://github.com/xju-arlab/hp-printer/releases/latest) · [macOS 下载](https://github.com/xju-arlab/hp-printer/releases/tag/macos-v0.2.4) · [GitCode 镜像](https://gitcode.com/xju-arlab/hp-printer/releases)**

1. 下载并运行 `ICTHubPrinterSetup.exe`。
2. 登录账号并安装；新用户可在安装器注册、完成邮箱验证。
3. 在 Word、PDF 阅读器等应用中按 **Ctrl+P**，选择 **算法实验室·惠普打印机**。

macOS 用户下载 `ICTHubPrinter-macos-arm64.dmg`，将应用拖入 Applications 后打开并添加打印机。在应用中登录 ICTHub 账号。Mac 会优先通过 HTTPS 直连树莓派。从校园网、VPN 等网络能访问树莓派时，打印和直播也会走直连。直连不可达时才走 Cloudflare Tunnel。

macOS 应用可查看本机最近 5 个任务，窗口在前台时每 15 秒更新。安装后，从任意应用向实验室队列打印，屏幕右下角会弹出监看窗口，显示任务状态、墨量、纸张和出纸口直播。完成后浮窗继续直播，点击关闭后摄像头休眠。连接、登录、缺纸和暂停会显示中文处理建议。实际出纸可通过直播或现场确认。[摄像头连接配置](docs/11-camera.md)

## 功能

- 使用 Windows 自带 IPP 驱动，无需安装惠普专用驱动。
- 实验室内网优先直连，公网通过账号授权打印。
- 支持重复、覆盖安装，复用已有打印队列。
- 显示打印机状态、缺纸与墨量，提供公开 [状态 API](https://hp.icthub.top/v1/status)。

服务端采用 **Python + uv + CUPS**，Windows 安装器采用 **C# WPF**，macOS 安装器采用 **SwiftUI**。CLI 打印、队列管理和 DOCX 上传转换待实现。

## 文档

[安装与运维](docs/09-windows-release.md) · [状态 API](docs/10-status-api.md) · [USB 摄像头监看](docs/11-camera.md) · [开发计划](docs/README.md) · [进度与验收](docs/progress.md)
