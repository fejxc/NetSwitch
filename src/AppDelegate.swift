import AppKit
import Network
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var settingsWindow: NSWindow?

    private var config = AppConfig.load()
    private var monitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.user.netswitch.monitor", qos: .utility)
    private let probeQueue = DispatchQueue(label: "com.user.netswitch.probe", qos: .utility)

    private var pendingWorkItem: DispatchWorkItem?
    private var lastPathFingerprint: String = ""
    private var lastSymbolName: String = ""
    private var lastTooltip: String = ""

    private var isChecking = false
    private var lastSwitchDate: Date = .distantPast
    private var lastProbeSummary: String = "尚未检测"
    private var lastCurrentLocation: String = NetworkManager.shared.getCurrentLocation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate instances
        let bundleID = Bundle.main.bundleIdentifier ?? "com.user.netswitch"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }

        menu.delegate = self
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        updateStatusIcon(location: lastCurrentLocation)

        configureNotifications()
        startNetworkMonitor()

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )

        LogStore.shared.append("NetSwitch 已启动（当前位置: \(lastCurrentLocation)）")
        scheduleEvaluation(delay: 1.0, reason: "启动检测")
    }

    func applicationWillTerminate(_ notification: Notification) {
        pendingWorkItem?.cancel()
        monitor?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - Notifications

    private func configureNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error = error {
                LogStore.shared.append("通知权限请求失败: \(error.localizedDescription)")
            } else if !granted {
                LogStore.shared.append("未授予系统通知权限，请在系统设置 → 通知 → NetSwitch 中开启")
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    private func sendNotification(title: String, body: String) {
        guard config.notifyOnSwitch else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "netswitch-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req) { error in
            if let error = error {
                LogStore.shared.append("发送通知失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Status Icon

    private func updateStatusIcon(location: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let button = self.statusItem.button else { return }
            let symbolName: String
            let tooltip: String
            if !self.config.autoSwitchEnabled {
                symbolName = "pause.circle.fill"
                tooltip = "NetSwitch — 自动切换已暂停（当前: \(location)）"
            } else if location == self.config.homeLocation {
                symbolName = "house.fill"
                tooltip = "NetSwitch — 当前: \(location)"
            } else {
                symbolName = "wifi"
                tooltip = "NetSwitch — 当前: \(location)"
            }
            if symbolName == self.lastSymbolName && tooltip == self.lastTooltip {
                return
            }
            self.lastSymbolName = symbolName
            self.lastTooltip = tooltip
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip) {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = location == self.config.homeLocation ? "⌂" : "W"
            }
            button.toolTip = tooltip
        }
    }

    // MARK: - Menu

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        let currentLoc = NetworkManager.shared.getCurrentLocation()
        lastCurrentLocation = currentLoc
        updateStatusIcon(location: currentLoc)

        let snap = NetworkManager.shared.getInterfaceSnapshot(
            interface: config.wifiInterface,
            serviceName: config.wifiServiceName
        )

        let header = NSMenuItem(title: "当前位置：\(currentLoc)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let modeText = snap.isManual ? "手动" : "DHCP"
        let info1 = NSMenuItem(title: "IP：\(snap.ipAddress)（\(modeText)）", action: nil, keyEquivalent: "")
        info1.isEnabled = false
        menu.addItem(info1)

        let info2 = NSMenuItem(title: "网关：\(snap.router)  |  DNS：\(snap.dns)", action: nil, keyEquivalent: "")
        info2.isEnabled = false
        menu.addItem(info2)

        let probeItem = NSMenuItem(title: "旁路由：\(lastProbeSummary)", action: nil, keyEquivalent: "")
        probeItem.isEnabled = false
        menu.addItem(probeItem)

        menu.addItem(.separator())

        let locations = NetworkManager.shared.listLocations()
        for loc in locations {
            let item = NSMenuItem(title: loc, action: #selector(selectLocation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = loc
            item.state = (loc == currentLoc) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let autoItem = NSMenuItem(
            title: "自动切换（按旁路由 MAC 识别）",
            action: #selector(toggleAutoSwitch),
            keyEquivalent: ""
        )
        autoItem.target = self
        autoItem.state = config.autoSwitchEnabled ? .on : .off
        menu.addItem(autoItem)

        let checkItem = NSMenuItem(title: "立即检测并切换", action: #selector(checkNow), keyEquivalent: "r")
        checkItem.target = self
        menu.addItem(checkItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置与日志…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 NetSwitch", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func selectLocation(_ sender: NSMenuItem) {
        guard let loc = sender.representedObject as? String else { return }
        lastSwitchDate = Date()
        let ok = NetworkManager.shared.switchLocation(to: loc)
        if ok {
            lastCurrentLocation = loc
            updateStatusIcon(location: loc)
            LogStore.shared.append("手动切换位置 -> \(loc)")
            sendNotification(title: "NetSwitch", body: "已手动切换到「\(loc)」")
        } else {
            LogStore.shared.append("手动切换失败 -> \(loc)")
        }
    }

    @objc private func toggleAutoSwitch() {
        config.autoSwitchEnabled.toggle()
        config.save()
        updateStatusIcon(location: lastCurrentLocation)
        LogStore.shared.append("自动切换已\(config.autoSwitchEnabled ? "开启" : "暂停")")
        if config.autoSwitchEnabled {
            scheduleEvaluation(delay: 0.3, reason: "重新开启自动切换")
        }
    }

    @objc private func checkNow() {
        scheduleEvaluation(delay: 0.1, reason: "手动检测", force: true)
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            let view = SettingsView(
                config: config,
                onSave: { [weak self] newConfig -> (Bool, String) in
                    guard let self = self else { return (false, "内部错误") }
                    self.lastSwitchDate = Date()
                    let applyResult = NetworkManager.shared.applyHomeManualConfig(newConfig)
                    guard applyResult.success else {
                        return applyResult
                    }
                    self.config = newConfig
                    self.config.save()
                    self.updateStatusIcon(location: self.lastCurrentLocation)
                    LogStore.shared.append("配置已更新（旁路由: \(newConfig.sideRouterIP) / \(newConfig.sideRouterMAC)）")
                    return applyResult
                },
                onRunCheckNow: { [weak self] in
                    self?.scheduleEvaluation(delay: 0.2, reason: "保存设置后检测", force: true)
                }
            )
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "NetSwitch 设置"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.center()
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Monitoring & Auto-Switching

    private func startNetworkMonitor() {
        let mon = NWPathMonitor(requiredInterfaceType: .wifi)
        mon.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            let gateways = path.gateways.map { $0.debugDescription }.sorted().joined(separator: ",")
            let ifaces = path.availableInterfaces.map { $0.name }.sorted().joined(separator: ",")
            let fingerprint = "\(path.status)|\(ifaces)|\(gateways)"
            if fingerprint == self.lastPathFingerprint {
                return
            }
            self.lastPathFingerprint = fingerprint
            if path.status == .satisfied {
                self.scheduleEvaluation(delay: 2.0, reason: "Wi-Fi 网络变化")
            }
        }
        mon.start(queue: monitorQueue)
        monitor = mon
    }

    @objc private func handleSleep() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
    }

    @objc private func handleWake() {
        lastPathFingerprint = ""
        scheduleEvaluation(delay: 3.0, reason: "系统唤醒")
    }

    private func scheduleEvaluation(delay: TimeInterval, reason: String, force: Bool = false) {
        pendingWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.evaluateAndSwitch(reason: reason, force: force)
        }
        pendingWorkItem = item
        probeQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func evaluateAndSwitch(reason: String, force: Bool) {
        if isChecking { return }
        if !force && !config.autoSwitchEnabled { return }
        if !force && Date().timeIntervalSince(lastSwitchDate) < TimeInterval(config.cooldownSeconds) {
            return
        }

        let expectedMAC = config.sideRouterMAC.trimmingCharacters(in: .whitespacesAndNewlines)
        if expectedMAC.isEmpty {
            lastProbeSummary = "未配置旁路由 MAC"
            return
        }

        isChecking = true
        defer { isChecking = false }

        // Zero-fork in-process check for Wi-Fi link & IPv4 address
        let link = NetworkManager.shared.getInterfaceIPv4(interface: config.wifiInterface)
        guard link.isActive else {
            lastProbeSummary = "Wi-Fi 未连接"
            return
        }
        guard let currentIP = link.ip, !currentIP.isEmpty else {
            return
        }

        let currentLoc = NetworkManager.shared.getCurrentLocation()
        lastCurrentLocation = currentLoc

        // Only retry twice when leaving home location to avoid false fallback on transient drops
        let retries = (currentLoc == config.homeLocation) ? 2 : 1
        let probe = NetworkManager.shared.probeRouter(
            ip: config.sideRouterIP,
            expectedMAC: expectedMAC,
            retries: retries
        )

        if probe.matchesExpected {
            lastProbeSummary = "在线匹配 (\(probe.mac ?? ""))"
        } else if probe.reachable {
            lastProbeSummary = "MAC 不匹配 (\(probe.mac ?? "未知"))"
        } else {
            lastProbeSummary = "不在线"
        }

        guard config.autoSwitchEnabled || force else {
            updateStatusIcon(location: currentLoc)
            return
        }

        let targetLoc = probe.matchesExpected ? config.homeLocation : config.autoLocation
        guard currentLoc != targetLoc else {
            updateStatusIcon(location: currentLoc)
            return
        }

        let available = NetworkManager.shared.listLocations()
        guard available.contains(targetLoc) else {
            LogStore.shared.append("错误：找不到目标网络位置 '\(targetLoc)'")
            return
        }

        lastSwitchDate = Date()
        LogStore.shared.append("[\(reason)] 切换位置: '\(currentLoc)' -> '\(targetLoc)' (ip=\(currentIP), 旁路由=\(lastProbeSummary))")
        if NetworkManager.shared.switchLocation(to: targetLoc) {
            lastCurrentLocation = targetLoc
            updateStatusIcon(location: targetLoc)
            LogStore.shared.append("已切换到 '\(targetLoc)'")
            let modeDesc = (targetLoc == config.homeLocation) ? "旁路由在线，已启用手动 IP" : "已恢复 DHCP 自动获取"
            sendNotification(title: "网络位置已自动切换", body: "「\(currentLoc)」→「\(targetLoc)」\n\(modeDesc)")
        } else {
            LogStore.shared.append("切换失败：'\(targetLoc)'")
        }
    }
}
