# NetSwitch

<p align="center">
  <img src="assets/AppIcon_1024.png" width="128" alt="NetSwitch Icon" />
</p>

轻量级 macOS 原生菜单栏应用（Swift + AppKit + SwiftUI + `Network.framework`），用于根据家庭旁路由的 **IP 可达性 + MAC 地址** 自动切换 macOS 网络位置（Location）。

## 为什么需要它

- macOS 的手动 IP / 网关 / DNS 是绑定在网卡（如 `Wi-Fi`）上的，而不是绑定在单个 SSID 上；出门连其他 Wi-Fi 时仍会沿用家里的旁路由配置。
- macOS 15+ 默认在命令行中隐藏了 Wi-Fi SSID（返回 `<redacted>`），传统按 Wi-Fi 名称切换的脚本容易失效。
- **NetSwitch** 通过同时校验旁路由 IP 是否 `ping` 通及 ARP 返回的 MAC 地址是否匹配，可靠识别家庭局域网，避免和外面同样使用 `192.168.0.x` 网段的 Wi-Fi 冲突。

## 主要功能

- 菜单栏常驻，实时显示当前网络位置、IP、模式（手动 / DHCP）、网关、DNS 与旁路由状态
- 检测到家庭旁路由在线且 MAC 匹配 → 自动切换到家庭网络位置（静态 IP / 网关 / DNS）
- 离开家庭网络或旁路由离线 → 自动切回 `Automatic`（DHCP）
- 支持手动一键切换位置、暂停 / 开启自动切换、立即检测
- 可视化设置窗口：
  - 自定义家庭位置、默认位置、旁路由 IP 与 MAC
  - 一键 **「捕获当前 MAC」**
  - 在线修改家庭位置的 **IP 地址、子网掩码、网关、DNS**（支持多个 DNS，逗号分隔）
  - 开关 **切换时发送系统通知**（`UserNotifications`）
  - 开关 **登录 macOS 时自动启动**（`LaunchAgent`）
  - 查看、刷新、打开或清空切换日志

## 构建与安装

环境要求：macOS 14.0+（Apple Silicon），已安装 Xcode Command Line Tools（`swiftc`）。

```bash
chmod +x build.sh
./build.sh
open -a /Applications/NetSwitch.app
```

日志路径：`~/Library/Logs/NetSwitch.log`

## 目录结构

```text
NetSwitch/
├── Info.plist
├── build.sh
├── assets/
│   ├── AppIcon.icns
│   ├── AppIcon_1024.png
│   └── AppIcon.iconset/
└── src/
    ├── main.swift
    ├── AppDelegate.swift
    ├── Config.swift
    ├── NetworkManager.swift
    └── SettingsView.swift
```
