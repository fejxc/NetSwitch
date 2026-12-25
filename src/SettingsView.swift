import SwiftUI
import AppKit

struct SettingsView: View {
    @State var config: AppConfig
    @State private var launchAtLogin: Bool = LaunchAgentHelper.isEnabled()
    @State private var availableLocations: [String] = NetworkManager.shared.listLocations()
    @State private var statusMessage: String = ""
    @State private var logText: String = LogStore.shared.readRecent()
    @State private var isCapturing: Bool = false

    let onSave: (AppConfig) -> (Bool, String)
    let onRunCheckNow: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("网络位置规则") {
                    Picker("家庭位置（旁路由）", selection: $config.homeLocation) {
                        ForEach(locationChoices(including: config.homeLocation), id: \.self) { loc in
                            Text(loc).tag(loc)
                        }
                    }

                    Picker("默认位置（其他 Wi-Fi）", selection: $config.autoLocation) {
                        ForEach(locationChoices(including: config.autoLocation), id: \.self) { loc in
                            Text(loc).tag(loc)
                        }
                    }

                    TextField("旁路由 IP", text: $config.sideRouterIP)
                        .textFieldStyle(.roundedBorder)

                    HStack {
                        TextField("旁路由 MAC 地址", text: $config.sideRouterMAC)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                        Button(isCapturing ? "捕获中…" : "捕获当前 MAC") {
                            captureMAC()
                        }
                        .disabled(isCapturing)
                    }

                    HStack {
                        TextField("Wi-Fi 网卡", text: $config.wifiInterface)
                            .textFieldStyle(.roundedBorder)
                        TextField("服务名", text: $config.wifiServiceName)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                Section("家庭位置静态 IP 与 DNS") {
                    TextField("本机 IP 地址", text: $config.homeIP)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))

                    TextField("子网掩码", text: $config.homeSubnetMask)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))

                    TextField("网关（路由器）", text: $config.homeGateway)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))

                    TextField("DNS（多个用逗号分隔）", text: $config.homeDNS)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }

                Section("行为") {
                    Toggle("自动检测并切换网络位置", isOn: $config.autoSwitchEnabled)
                    Toggle("切换位置时发送系统通知", isOn: $config.notifyOnSwitch)
                    Toggle("登录 macOS 时自动启动 NetSwitch", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { _, newValue in
                            if !LaunchAgentHelper.setEnabled(newValue) {
                                statusMessage = "设置开机自启失败"
                            } else {
                                statusMessage = newValue ? "已开启开机自启" : "已关闭开机自启"
                            }
                        }
                }

                Section("最近日志") {
                    ScrollView {
                        Text(logText)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(6)
                    }
                    .frame(height: 115)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.gray.opacity(0.25), lineWidth: 1)
                    )

                    HStack {
                        Button("刷新日志") {
                            logText = LogStore.shared.readRecent()
                        }
                        Button("打开日志文件") {
                            NSWorkspace.shared.activateFileViewerSelecting([LogStore.shared.logURL])
                        }
                        Spacer()
                        Button("清空日志") {
                            LogStore.shared.clear()
                            logText = "暂无日志记录。"
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("保存并应用") {
                    config.sideRouterMAC = NetworkManager.shared.normalizeMAC(config.sideRouterMAC)
                    let result = onSave(config)
                    statusMessage = result.1
                    if result.0 {
                        onRunCheckNow()
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        logText = LogStore.shared.readRecent()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 490, height: 640)
        .onAppear {
            availableLocations = NetworkManager.shared.listLocations()
            launchAtLogin = LaunchAgentHelper.isEnabled()
            logText = LogStore.shared.readRecent()
        }
    }

    private func locationChoices(including current: String) -> [String] {
        var list = availableLocations
        if !list.contains(current), !current.isEmpty {
            list.append(current)
        }
        return list
    }

    private func captureMAC() {
        let ip = config.sideRouterIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else {
            statusMessage = "请先填写旁路由 IP"
            return
        }
        isCapturing = true
        statusMessage = "正在探测 \(ip)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = NetworkManager.shared.probeRouter(ip: ip, expectedMAC: "", retries: 2)
            DispatchQueue.main.async {
                isCapturing = false
                if result.reachable, let mac = result.mac {
                    config.sideRouterMAC = mac
                    statusMessage = "已捕获 MAC: \(mac)"
                } else if result.reachable {
                    statusMessage = "ping 通了 \(ip)，但未能读取 MAC"
                } else {
                    statusMessage = "无法连接到 \(ip)"
                }
            }
        }
    }
}
