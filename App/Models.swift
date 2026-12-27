import Foundation

/// 只用自己的连接方式：自建 Agent 拉指标，HTTP/TCP 只探活。
enum ProbeKind: String, Codable, CaseIterable, Identifiable {
    case customJSON = "自建 Agent", httpPing = "HTTP 探活", tcpPing = "TCP 探活"
    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        // 旧版本存的第三方面板类型迁移为自建 Agent，服务器不丢，改填自己的 Agent 地址即可。
        self = ProbeKind(rawValue: raw) ?? .customJSON
    }
}

/// 一个站点 = 一组服务器，可多站点切换。
/// Token 只存 Keychain（KeychainHelper，key = "site-<id>"）：内存里保留一份
/// 供 ProbeClient/编辑页直接用，编码进 JSON 时不写明文；旧 JSON 里的明文
/// token 解码时立即迁移进 Keychain，下次保存编码即清掉明文。
struct Site: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = "默认站点"
    var baseURL = ""
    var token = ""

    var tokenKeychainKey: String { "site-\(id.uuidString)" }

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
        // 旧版明文 token：迁移进 Keychain；新版 JSON 无 token，从 Keychain 读回。
        if let legacy = try c.decodeIfPresent(String.self, forKey: .token), !legacy.isEmpty {
            token = legacy
            KeychainHelper.save(legacy, key: tokenKeychainKey)
        } else {
            token = KeychainHelper.load(key: tokenKeychainKey) ?? ""
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(baseURL, forKey: .baseURL)
        // token 不编码：只存 Keychain，JSON/备份里不留明文。
    }
}

struct ServerNode: Identifiable, Codable, Equatable {
    var id = UUID()
    var siteID: UUID?
    var name = ""
    var host = ""
    var kind: ProbeKind = .customJSON
    var url = ""
    /// 只存 Keychain（key = "server-<id>"），内存保留一份供 ProbeClient/编辑页用；
    /// 编码不写明文，旧 JSON 明文解码时迁移（同 Site）。
    var token = ""
    var tokenKeychainKey: String { "server-\(id.uuidString)" }
    var port = 22
    var group = "默认"
    var region = ""          // 地区，如 JP / US / 香港
    var tags = ""            // 逗号分隔标签
    var price = 0.0          // 续费价格，0 = 未填
    var currency = "CNY"
    var billingCycleDays = 30
    var cpuAlert = 90.0
    var memAlert = 90.0
    var diskAlert = 90.0
    var alertsEnabled = true
    var sshUser = "root"
    var sshPort = 22
    /// 旧内置终端字段（终端已移除）：保留 Codable 兼容旧数据，
    /// 删字段会让旧 JSON 多余键被忽略其实无害，但保留可无损往返。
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

    enum CodingKeys: String, CodingKey {
        case id, siteID, name, host, kind, url, token, port, group
        case cpuAlert, memAlert, diskAlert, alertsEnabled
        case sshUser, sshPort, sshAuthMethod, expiryDate, expiryRemindDays, trafficQuotaGB, trafficResetDay
        case region, tags, price, currency, billingCycleDays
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
        if let legacy = try c.decodeIfPresent(String.self, forKey: .token), !legacy.isEmpty {
            token = legacy
            KeychainHelper.save(legacy, key: tokenKeychainKey)
        } else {
            token = KeychainHelper.load(key: tokenKeychainKey) ?? ""
        }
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
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? ""
        tags = try c.decodeIfPresent(String.self, forKey: .tags) ?? ""
        price = try c.decodeIfPresent(Double.self, forKey: .price) ?? 0
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "CNY"
        billingCycleDays = try c.decodeIfPresent(Int.self, forKey: .billingCycleDays) ?? 30
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(siteID, forKey: .siteID)
        try c.encode(name, forKey: .name)
        try c.encode(host, forKey: .host)
        try c.encode(kind, forKey: .kind)
        try c.encode(url, forKey: .url)
        // token 不编码：只存 Keychain，JSON/备份里不留明文。
        try c.encode(port, forKey: .port)
        try c.encode(group, forKey: .group)
        try c.encode(cpuAlert, forKey: .cpuAlert)
        try c.encode(memAlert, forKey: .memAlert)
        try c.encode(diskAlert, forKey: .diskAlert)
        try c.encode(alertsEnabled, forKey: .alertsEnabled)
        try c.encode(sshUser, forKey: .sshUser)
        try c.encode(sshPort, forKey: .sshPort)
        try c.encode(sshAuthMethod, forKey: .sshAuthMethod)
        try c.encodeIfPresent(expiryDate, forKey: .expiryDate)
        try c.encode(expiryRemindDays, forKey: .expiryRemindDays)
        try c.encode(trafficQuotaGB, forKey: .trafficQuotaGB)
        try c.encode(trafficResetDay, forKey: .trafficResetDay)
        try c.encode(region, forKey: .region)
        try c.encode(tags, forKey: .tags)
        try c.encode(price, forKey: .price)
        try c.encode(currency, forKey: .currency)
        try c.encode(billingCycleDays, forKey: .billingCycleDays)
        try c.encode(latencyAlertMs, forKey: .latencyAlertMs)
        try c.encode(loadAlert, forKey: .loadAlert)
        try c.encode(swapAlert, forKey: .swapAlert)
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
    // 硬件信息（自己的 Agent 有才显示，不编造）
    var hostname = ""; var cpuModel = ""; var cpuCores: Double?
    var kernel = ""; var arch = ""; var virtualization = ""; var gpu = ""
    var memUsed: Double?; var memTotal: Double?; var diskUsed: Double?; var diskTotal: Double?
    var swapUsed: Double?; var swapTotal: Double?; var connections: Double?
    var cpuTemp: Double?; var gpuPercent: Double?; var dockerContainers: Double?
    /// Agent 上报的 Tailscale 状态（agent JSON 的 tailscale 字段），没有就不显示。
    var tailscale: TailscaleStatus?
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
    var load1: Double = 0; var swap: Double = 0

    enum CodingKeys: String, CodingKey { case id, date, cpu, memory, netIn, netOut, trafficIn, trafficOut, disk, latencyMs, load1, swap }
    init(cpu: Double, memory: Double, netIn: Double, netOut: Double, trafficIn: Double = 0, trafficOut: Double = 0,
         disk: Double = 0, latencyMs: Double = 0, load1: Double = 0, swap: Double = 0, date: Date = Date()) {
        self.date = date
        self.cpu = cpu; self.memory = memory; self.netIn = netIn; self.netOut = netOut
        self.trafficIn = trafficIn; self.trafficOut = trafficOut
        self.disk = disk; self.latencyMs = latencyMs; self.load1 = load1; self.swap = swap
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
        load1 = try c.decodeIfPresent(Double.self, forKey: .load1) ?? 0
        swap = try c.decodeIfPresent(Double.self, forKey: .swap) ?? 0
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // id 只供 SwiftUI 图表标识，落盘不写：每台至多 6000 点、
        // 每 15 秒整份编码一次，省掉每点一个 UUID 字符串的
        // 编码/解码/存储成本；旧数据带 id 照样解（decodeIfPresent）。
        try c.encode(date, forKey: .date)
        try c.encode(cpu, forKey: .cpu)
        try c.encode(memory, forKey: .memory)
        try c.encode(netIn, forKey: .netIn)
        try c.encode(netOut, forKey: .netOut)
        try c.encode(trafficIn, forKey: .trafficIn)
        try c.encode(trafficOut, forKey: .trafficOut)
        try c.encode(disk, forKey: .disk)
        try c.encode(latencyMs, forKey: .latencyMs)
        try c.encode(load1, forKey: .load1)
        try c.encode(swap, forKey: .swap)
    }
}

// MARK: - Tailscale（Agent 上报 tailscale 字段 / Tailscale API 备选源共用）

/// tailnet 里的一台设备。字段与 agent JSON 对齐：
/// hostname/dns_name/ips/os/online/active/relay/cur_addr/
/// rx_bytes/tx_bytes/last_seen/latency_ms/exit_node。
struct TailscalePeer: Identifiable, Codable, Equatable {
    var hostname = ""
    var dnsName = ""
    var ips: [String] = []
    var os = ""
    var online = false
    /// 是否与本机有活跃连接（agent 的 active）。
    var active = false
    /// 经 DERP 中继时的区域码（如 hkg），直连时为空。
    var relay = ""
    /// 直连地址（ip:port），经 DERP 或未连接时为空。
    var curAddr = ""
    /// 仅 Tailscale API 有：首选 DERP 区域，不代表当前走中继
    /// （API 没有直连/中继信息，不能拿它冒充 relay）。
    var preferredDERP = ""
    var rxBytes: Double?
    var txBytes: Double?
    var lastSeen: Date?
    var latencyMs: Double?
    var exitNode = false
    /// 是否为上报这份状态的本机（self）。
    var isSelf = false

    var id: String {
        let base = dnsName.isEmpty ? (ips.first ?? hostname) : dnsName
        return base.isEmpty ? hostname : base
    }
    var displayName: String {
        if !hostname.isEmpty { return hostname }
        if !dnsName.isEmpty { return dnsName.split(separator: ".").first.map(String.init) ?? dnsName }
        return ips.first ?? "未命名设备"
    }
    /// 连接方式：直连看 cur_addr，中继看 relay，都没有就如实说在线/离线。
    var connectionText: String {
        if isSelf { return "本机" }
        if !online { return "离线" }
        if !curAddr.isEmpty { return "直连" }
        if !relay.isEmpty { return "DERP · \(relay)" }
        if active { return "已连接" }
        return "在线"
    }
    var isDirect: Bool { online && !isSelf && !curAddr.isEmpty }
    var isRelayed: Bool { online && !isSelf && curAddr.isEmpty && !relay.isEmpty }
}

/// 一份 tailnet 状态：本机 + 其它设备。
struct TailscaleStatus: Codable, Equatable {
    var selfPeer: TailscalePeer?
    var peers: [TailscalePeer] = []
    /// 数据来源："agent"（设备上报）或 "api"（Tailscale API 备选源）。
    var source = "agent"

    var allPeers: [TailscalePeer] { (selfPeer.map { [$0] } ?? []) + peers }
    // 计数不走 allPeers：那会每次分配一整份新数组，summary 一屏
    // 要算五个数，等于白拷五遍 peer 列表。
    var totalCount: Int { peers.count + (selfPeer == nil ? 0 : 1) }
    var onlineCount: Int {
        peers.reduce(selfPeer?.online == true ? 1 : 0) { $0 + ($1.online ? 1 : 0) }
    }
    var directCount: Int { peers.reduce(0) { $0 + ($1.isDirect ? 1 : 0) } }
    var relayedCount: Int { peers.reduce(0) { $0 + ($1.isRelayed ? 1 : 0) } }
    var exitNodeCount: Int {
        peers.reduce(selfPeer?.exitNode == true ? 1 : 0) { $0 + ($1.exitNode ? 1 : 0) }
    }
    var isEmpty: Bool { selfPeer == nil && peers.isEmpty }
}
