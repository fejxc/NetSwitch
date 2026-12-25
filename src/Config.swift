import Foundation

struct AppConfig: Codable, Equatable {
    var homeLocation: String = "Home"
    var autoLocation: String = "Automatic"
    var wifiInterface: String = "en0"
    var wifiServiceName: String = "Wi-Fi"
    var sideRouterIP: String = "192.168.1.2"
    var sideRouterMAC: String = ""
    var homeIP: String = "192.168.1.100"
    var homeSubnetMask: String = "255.255.255.0"
    var homeGateway: String = "192.168.1.2"
    var homeDNS: String = "192.168.1.2"
    var autoSwitchEnabled: Bool = true
    var notifyOnSwitch: Bool = true
    var cooldownSeconds: Int = 8

    static let defaultsKey = "com.user.netswitch.config"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        homeLocation = try c.decodeIfPresent(String.self, forKey: .homeLocation) ?? "Home"
        autoLocation = try c.decodeIfPresent(String.self, forKey: .autoLocation) ?? "Automatic"
        wifiInterface = try c.decodeIfPresent(String.self, forKey: .wifiInterface) ?? "en0"
        wifiServiceName = try c.decodeIfPresent(String.self, forKey: .wifiServiceName) ?? "Wi-Fi"
        sideRouterIP = try c.decodeIfPresent(String.self, forKey: .sideRouterIP) ?? "192.168.1.2"
        sideRouterMAC = try c.decodeIfPresent(String.self, forKey: .sideRouterMAC) ?? ""
        homeIP = try c.decodeIfPresent(String.self, forKey: .homeIP) ?? "192.168.1.100"
        homeSubnetMask = try c.decodeIfPresent(String.self, forKey: .homeSubnetMask) ?? "255.255.255.0"
        homeGateway = try c.decodeIfPresent(String.self, forKey: .homeGateway) ?? "192.168.1.2"
        homeDNS = try c.decodeIfPresent(String.self, forKey: .homeDNS) ?? "192.168.1.2"
        autoSwitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchEnabled) ?? true
        notifyOnSwitch = try c.decodeIfPresent(Bool.self, forKey: .notifyOnSwitch) ?? true
        cooldownSeconds = try c.decodeIfPresent(Int.self, forKey: .cooldownSeconds) ?? 8
    }

    static func load() -> AppConfig {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

struct InterfaceSnapshot {
    var isActive: Bool = false
    var ipAddress: String = "未连接"
    var router: String = "-"
    var dns: String = "-"
    var isManual: Bool = false
}

struct RouterProbeResult {
    var reachable: Bool
    var mac: String?
    var matchesExpected: Bool
}
