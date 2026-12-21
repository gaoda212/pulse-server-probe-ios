import Foundation

enum ProbeKind: String, Codable, CaseIterable, Identifiable {
    case customJSON = "自建 Agent JSON", nezha = "哪吒面板", komari = "Komari", beszel = "Beszel", httpPing = "HTTP 探活", tcpPing = "TCP 探活"
    var id: String { rawValue }
}

/// 一个站点 = 一套面板 / 一组服务器，可多站点切换。
struct Site: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = "默认站点"
    var baseURL = ""
    var token = ""

    enum CodingKeys: String, CodingKey { case id, name, baseURL, token }
    init() {}
    init(name: String, baseURL: String, token: String) {
        self.name = name; self.baseURL = baseURL; self.token = token
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "默认站点"
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
    }
}

struct ServerNode: Identifiable, Codable, Equatable {
    var id = UUID()
    var siteID: UUID?
    var name = ""
    var host = ""
    var kind: ProbeKind = .customJSON
    var url = ""
    var token = ""
    var port = 22
    var group = "默认"
    var cpuAlert = 90.0
    var memAlert = 90.0
    var diskAlert = 90.0
    var alertsEnabled = true
    var sshUser = "root"
    var sshPort = 22
    /// 内置终端认证方式："password" 或 "key"（App 内生成的 ed25519 密钥，私钥只存 Keychain）。
    var sshAuthMethod = "password"
    var expiryDate: Date?
    var expiryRemindDays = 7
    var trafficQuotaGB = 0.0
    var trafficResetDay = 1
    /// 0 = 不告警。延迟阈值（毫秒）与 1 分钟负载阈值、Swap 阈值（%）。
    var latencyAlertMs = 0
    var loadAlert = 0.0
    var swapAlert = 0.0

    var daysToExpiry: Int? {
        guard let expiryDate else { return nil }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: expiryDate)).day
    }
    var sshTarget: String { host.isEmpty ? url : host }
    var sshCommand: String { "ssh -p \(sshPort) \(sshUser.isEmpty ? "root" : sshUser)@\(sshTarget)" }

    enum CodingKeys: String, CodingKey {
        case id, siteID, name, host, kind, url, token, port, group
        case cpuAlert, memAlert, diskAlert, alertsEnabled
        case sshUser, sshPort, sshAuthMethod, expiryDate, expiryRemindDays, trafficQuotaGB, trafficResetDay
        case latencyAlertMs, loadAlert, swapAlert
    }
    init() {}
    init(name: String) { self.name = name }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        siteID = try c.decodeIfPresent(UUID.self, forKey: .siteID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        kind = try c.decodeIfPresent(ProbeKind.self, forKey: .kind) ?? .customJSON
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? "默认"
        cpuAlert = try c.decodeIfPresent(Double.self, forKey: .cpuAlert) ?? 90
        memAlert = try c.decodeIfPresent(Double.self, forKey: .memAlert) ?? 90
        diskAlert = try c.decodeIfPresent(Double.self, forKey: .diskAlert) ?? 90
        alertsEnabled = try c.decodeIfPresent(Bool.self, forKey: .alertsEnabled) ?? true
        sshUser = try c.decodeIfPresent(String.self, forKey: .sshUser) ?? "root"
        sshPort = try c.decodeIfPresent(Int.self, forKey: .sshPort) ?? 22
        sshAuthMethod = try c.decodeIfPresent(String.self, forKey: .sshAuthMethod) ?? "password"
        expiryDate = try c.decodeIfPresent(Date.self, forKey: .expiryDate)
        expiryRemindDays = try c.decodeIfPresent(Int.self, forKey: .expiryRemindDays) ?? 7
        trafficQuotaGB = try c.decodeIfPresent(Double.self, forKey: .trafficQuotaGB) ?? 0
        trafficResetDay = try c.decodeIfPresent(Int.self, forKey: .trafficResetDay) ?? 1
        latencyAlertMs = try c.decodeIfPresent(Int.self, forKey: .latencyAlertMs) ?? 0
        loadAlert = try c.decodeIfPresent(Double.self, forKey: .loadAlert) ?? 0
        swapAlert = try c.decodeIfPresent(Double.self, forKey: .swapAlert) ?? 0
    }
}

struct Metrics: Codable, Equatable {
    var online = false
    var cpu: Double?; var memory: Double?; var disk: Double?
    var load1: Double?; var load5: Double?; var load15: Double?
    var netIn: Double?; var netOut: Double?
    var trafficIn: Double?; var trafficOut: Double?
    var swap: Double?; var processCount: Double?; var uptime: Double?; var latencyMs: Double?
    var os = ""; var message = ""; var updatedAt = Date()
    var trafficTotal: Double? {
        if trafficIn == nil && trafficOut == nil { return nil }
        return (trafficIn ?? 0) + (trafficOut ?? 0)
    }
}

struct HistoryPoint: Identifiable, Codable {
    var id = UUID(); var date = Date()
    var cpu: Double; var memory: Double; var netIn: Double; var netOut: Double
    var trafficIn: Double = 0; var trafficOut: Double = 0
    var disk: Double = 0; var latencyMs: Double = 0

    enum CodingKeys: String, CodingKey { case id, date, cpu, memory, netIn, netOut, trafficIn, trafficOut, disk, latencyMs }
    init(cpu: Double, memory: Double, netIn: Double, netOut: Double, trafficIn: Double = 0, trafficOut: Double = 0,
         disk: Double = 0, latencyMs: Double = 0, date: Date = Date()) {
        self.date = date
        self.cpu = cpu; self.memory = memory; self.netIn = netIn; self.netOut = netOut
        self.trafficIn = trafficIn; self.trafficOut = trafficOut
        self.disk = disk; self.latencyMs = latencyMs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        cpu = try c.decodeIfPresent(Double.self, forKey: .cpu) ?? 0
        memory = try c.decodeIfPresent(Double.self, forKey: .memory) ?? 0
        netIn = try c.decodeIfPresent(Double.self, forKey: .netIn) ?? 0
        netOut = try c.decodeIfPresent(Double.self, forKey: .netOut) ?? 0
        trafficIn = try c.decodeIfPresent(Double.self, forKey: .trafficIn) ?? 0
        trafficOut = try c.decodeIfPresent(Double.self, forKey: .trafficOut) ?? 0
        disk = try c.decodeIfPresent(Double.self, forKey: .disk) ?? 0
        latencyMs = try c.decodeIfPresent(Double.self, forKey: .latencyMs) ?? 0
    }
}
