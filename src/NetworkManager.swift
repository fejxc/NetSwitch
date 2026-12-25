import Foundation
import Darwin

final class LogStore {
    static let shared = LogStore()

    let logURL: URL
    private let queue = DispatchQueue(label: "com.user.netswitch.log", qos: .background)
    private let formatter: DateFormatter

    private init() {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.logURL = logsDir.appendingPathComponent("NetSwitch.log")

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        self.formatter = df
    }

    func append(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        queue.async { [logURL] in
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: logURL.path),
                   let handle = try? FileHandle(forWritingTo: logURL) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: logURL, options: .atomic)
                }
            }
            self.trimIfNeeded()
        }
    }

    func readRecent(maxLines: Int = 80) -> String {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8), !text.isEmpty else {
            return "暂无日志记录。"
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count <= maxLines {
            return text
        }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    func clear() {
        queue.async { [logURL] in
            try? "".write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    private func trimIfNeeded() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 64 * 1024 else { return }
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if lines.count > 300 {
            let kept = lines.suffix(200).joined(separator: "\n") + "\n"
            try? kept.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }
}

enum Shell {
    @discardableResult
    static func run(_ executable: String, _ args: [String]) -> (status: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, output)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}

final class NetworkManager {
    static let shared = NetworkManager()

    func normalizeMAC(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: ":")
        let parts = cleaned.split(separator: ":").map { part -> String in
            part.count == 1 ? "0\(part)" : String(part)
        }
        return parts.joined(separator: ":")
    }

    func listLocations() -> [String] {
        let res = Shell.run("/usr/sbin/networksetup", ["-listlocations"])
        guard res.status == 0 else { return [] }
        return res.output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func getCurrentLocation() -> String {
        let res = Shell.run("/usr/sbin/networksetup", ["-getcurrentlocation"])
        return res.status == 0 ? res.output : "Unknown"
    }

    @discardableResult
    func switchLocation(to location: String) -> Bool {
        let res = Shell.run("/usr/sbin/networksetup", ["-switchtolocation", location])
        return res.status == 0
    }

    func applyHomeManualConfig(_ config: AppConfig) -> (success: Bool, message: String) {
        let ip = config.homeIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let mask = config.homeSubnetMask.trimmingCharacters(in: .whitespacesAndNewlines)
        let gw = config.homeGateway.trimmingCharacters(in: .whitespacesAndNewlines)
        let dnsTokens = config.homeDNS
            .replacingOccurrences(of: "，", with: ",")
            .split { $0 == "," || $0 == " " || $0 == "\n" || $0 == ";" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard isValidIPv4(ip) else { return (false, "本机 IP 格式不正确") }
        guard isValidIPv4(mask) else { return (false, "子网掩码格式不正确") }
        guard isValidIPv4(gw) else { return (false, "网关地址格式不正确") }
        for d in dnsTokens {
            guard isValidIPv4(d) else { return (false, "DNS 格式不正确：\(d)") }
        }

        let locations = listLocations()
        guard locations.contains(config.homeLocation) else {
            return (false, "找不到网络位置「\(config.homeLocation)」")
        }

        let originalLocation = getCurrentLocation()
        if originalLocation != config.homeLocation {
            guard switchLocation(to: config.homeLocation) else {
                return (false, "切换到「\(config.homeLocation)」失败")
            }
        }

        let manualRes = Shell.run("/usr/sbin/networksetup", ["-setmanual", config.wifiServiceName, ip, mask, gw])
        guard manualRes.status == 0 else {
            if originalLocation != config.homeLocation {
                switchLocation(to: originalLocation)
            }
            return (false, "设置手动 IP 失败：\(manualRes.output)")
        }

        let dnsArgs = ["-setdnsservers", config.wifiServiceName] + (dnsTokens.isEmpty ? ["Empty"] : dnsTokens)
        let dnsRes = Shell.run("/usr/sbin/networksetup", dnsArgs)
        guard dnsRes.status == 0 else {
            if originalLocation != config.homeLocation {
                switchLocation(to: originalLocation)
            }
            return (false, "设置 DNS 失败：\(dnsRes.output)")
        }

        if originalLocation != config.homeLocation {
            switchLocation(to: originalLocation)
        }

        let dnsDesc = dnsTokens.isEmpty ? "自动" : dnsTokens.joined(separator: ", ")
        LogStore.shared.append("已更新「\(config.homeLocation)」静态配置: IP=\(ip), 掩码=\(mask), 网关=\(gw), DNS=\(dnsDesc)")
        return (true, "已保存并应用到「\(config.homeLocation)」")
    }

    func isValidIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard let num = Int(part), num >= 0, num <= 255 else { return false }
        }
        return true
    }

    /// Zero-fork in-process check using POSIX getifaddrs().
    func getInterfaceIPv4(interface: String) -> (isActive: Bool, ip: String?) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return (false, nil)
        }
        defer { freeifaddrs(ifaddr) }

        var isActive = false
        var ip: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let info = current.pointee
            let name = String(cString: info.ifa_name)
            if name == interface {
                let flags = Int32(info.ifa_flags)
                if (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 {
                    isActive = true
                }
                if let addr = info.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                    var hostname = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    if inet_ntop(AF_INET, &sin.sin_addr, &hostname, socklen_t(INET_ADDRSTRLEN)) != nil {
                        ip = String(cString: hostname)
                    }
                }
            }
            ptr = info.ifa_next
        }
        return (isActive, ip)
    }

    func getInterfaceSnapshot(interface: String, serviceName: String) -> InterfaceSnapshot {
        var snap = InterfaceSnapshot()

        let link = getInterfaceIPv4(interface: interface)
        snap.isActive = link.isActive
        if let ip = link.ip, !ip.isEmpty {
            snap.ipAddress = ip
        } else {
            snap.ipAddress = snap.isActive ? "正在获取…" : "未连接"
        }

        let infoRes = Shell.run("/usr/sbin/networksetup", ["-getinfo", serviceName])
        if infoRes.status == 0 {
            snap.isManual = infoRes.output.contains("Manual Configuration")
            for line in infoRes.output.split(separator: "\n") {
                if line.hasPrefix("Router:") {
                    snap.router = line.replacingOccurrences(of: "Router:", with: "").trimmingCharacters(in: .whitespaces)
                }
            }
        }

        let dnsRes = Shell.run("/usr/sbin/networksetup", ["-getdnsservers", serviceName])
        if dnsRes.status == 0 {
            if dnsRes.output.contains("There aren't any DNS Servers") {
                snap.dns = "自动 (DHCP)"
            } else {
                snap.dns = dnsRes.output.split(separator: "\n").joined(separator: ", ")
            }
        }

        return snap
    }

    func probeRouter(ip: String, expectedMAC: String, retries: Int = 2) -> RouterProbeResult {
        let normalizedExpected = normalizeMAC(expectedMAC)
        for attempt in 1...max(1, retries) {
            let pingRes = Shell.run("/sbin/ping", ["-c", "1", "-t", "1", ip])
            if pingRes.status == 0 {
                let arpRes = Shell.run("/usr/sbin/arp", ["-n", ip])
                if arpRes.status == 0, let rawMAC = extractMAC(from: arpRes.output) {
                    let norm = normalizeMAC(rawMAC)
                    return RouterProbeResult(
                        reachable: true,
                        mac: norm,
                        matchesExpected: norm == normalizedExpected
                    )
                }
                return RouterProbeResult(reachable: true, mac: nil, matchesExpected: false)
            }
            if attempt < retries {
                Thread.sleep(forTimeInterval: 0.8)
            }
        }
        return RouterProbeResult(reachable: false, mac: nil, matchesExpected: false)
    }

    private func extractMAC(from arpOutput: String) -> String? {
        guard let atRange = arpOutput.range(of: " at ") else { return nil }
        let rest = arpOutput[atRange.upperBound...]
        guard let token = rest.split(separator: " ").first else { return nil }
        let mac = String(token)
        if mac == "(incomplete)" || mac.isEmpty { return nil }
        return mac
    }
}

enum LaunchAgentHelper {
    static let label = "com.user.netswitch"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static func isEnabled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) -> Bool {
        let uid = getuid()
        if enabled {
            guard let execPath = Bundle.main.executablePath else { return false }
            let dir = plistURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let plistContent = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>Label</key>
              <string>\(label)</string>
              <key>ProgramArguments</key>
              <array>
                <string>\(execPath)</string>
              </array>
              <key>RunAtLoad</key>
              <true/>
              <key>KeepAlive</key>
              <false/>
            </dict>
            </plist>
            """
            do {
                try plistContent.write(to: plistURL, atomically: true, encoding: .utf8)
                Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)", plistURL.path])
                // Note: don't immediately re-bootstrap right here while already running,
                // or macOS will respect RunAtLoad and relaunch only on next login (single-instance guards it anyway).
                return true
            } catch {
                return false
            }
        } else {
            Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)", plistURL.path])
            try? FileManager.default.removeItem(at: plistURL)
            return true
        }
    }
}
