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

struct ServerNode: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var host = ""
    var kind: ProbeKind = .customJSON
    var url = ""
    /// 只存 Keychain（key = "server-<id>"），内存保留一份供 ProbeClient/编辑页用；
    /// 编码不写明文，旧 JSON 明文解码时迁移。
    var token = ""
    var tokenKeychainKey: String { "server-\(id.uuidString)" }
    var port = 22
    var region = ""          // 地区，如 JP / US / 香港


    // 旧 JSON 的 siteID/告警阈值等键不在这里：解码自动忽略。
    enum CodingKeys: String, CodingKey {
        case id, name, host, kind, url, token, port, region
    }
    init() {}
    init(name: String) { self.name = name }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        kind = try c.decodeIfPresent(ProbeKind.self, forKey: .kind) ?? .customJSON
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        // URL 里夹带的 ?token= / user:pass@ 不再明文落盘：
        // 抽出来当 Token 存钥匙串，URL 本身剥干净再保存。
        let extracted = URLCredentials.extract(from: url)
        url = extracted.cleaned
        if let legacy = try c.decodeIfPresent(String.self, forKey: .token), !legacy.isEmpty {
            token = legacy
            KeychainHelper.save(legacy, key: tokenKeychainKey)
        } else if let urlToken = extracted.token, !urlToken.isEmpty {
            // URL 夹带的 token 抽出来就必须用上：只剥 URL 不接
            // token，重写 JSON 后凭据直接丢（旧版 bug）。
            // 保存失败时 Store 的迁移验证不过、旧 JSON 不覆盖。
            token = urlToken
            KeychainHelper.save(urlToken, key: tokenKeychainKey)
        } else {
            token = KeychainHelper.load(key: tokenKeychainKey) ?? ""
        }
        port = min(max(try c.decodeIfPresent(Int.self, forKey: .port) ?? 22, 1), 65535)
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? ""
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(host, forKey: .host)
        try c.encode(kind, forKey: .kind)
        try c.encode(URLCredentials.stripURLCredentials(url), forKey: .url)
        // token 不编码：只存 Keychain，JSON/备份里不留明文。
        try c.encode(port, forKey: .port)
        try c.encode(region, forKey: .region)
    }
}

struct Metrics: Codable, Equatable {
    var online = false
    var cpu: Double?; var memory: Double?; var disk: Double?
    var load1: Double?; var load5: Double?; var load15: Double?
    var netIn: Double?; var netOut: Double?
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
}

struct HistoryPoint: Identifiable, Codable {
    var id = UUID(); var date = Date()
    var cpu: Double; var memory: Double; var netIn: Double; var netOut: Double
    var disk: Double = 0; var latencyMs: Double = 0
    var load1: Double = 0; var swap: Double = 0

    enum CodingKeys: String, CodingKey { case id, date, cpu, memory, netIn, netOut, disk, latencyMs, load1, swap }
    init(cpu: Double, memory: Double, netIn: Double, netOut: Double,
         disk: Double = 0, latencyMs: Double = 0, load1: Double = 0, swap: Double = 0, date: Date = Date()) {
        self.date = date
        self.cpu = cpu; self.memory = memory; self.netIn = netIn; self.netOut = netOut
        self.disk = disk; self.latencyMs = latencyMs; self.load1 = load1; self.swap = swap
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        // 旧历史数值清洗：NaN/超大值进图表摘要 Int 转换会崩、整份编码也会失败。
        func clean(_ key: CodingKeys, _ cap: Double) throws -> Double {
            let v = try c.decodeIfPresent(Double.self, forKey: key) ?? 0
            return v.isFinite ? min(max(v, 0), cap) : 0
        }
        cpu = try clean(.cpu, 100)
        memory = try clean(.memory, 100)
        netIn = try clean(.netIn, 9.0e15)
        netOut = try clean(.netOut, 9.0e15)
        disk = try clean(.disk, 100)
        latencyMs = try clean(.latencyMs, 600_000)
        load1 = try clean(.load1, 1_000_000)
        swap = try clean(.swap, 100)
    }
    /// 图表/落盘前清洗：新 Agent 字段变化或旧历史损坏时，
    /// NaN/超大值/未来时间戳不进 Charts（重复时间戳由
    /// HistoryPolicy 去重）。内存构造的点也走同一口径。
    func sanitized(now: Date = Date()) -> HistoryPoint? {
        guard date.timeIntervalSince1970.isFinite,
              date <= now.addingTimeInterval(300) else { return nil }
        func clean(_ v: Double, _ cap: Double) -> Double {
            v.isFinite ? min(max(v, 0), cap) : 0
        }
        return HistoryPoint(cpu: clean(cpu, 100), memory: clean(memory, 100),
                            netIn: clean(netIn, 9.0e15), netOut: clean(netOut, 9.0e15),
                            disk: clean(disk, 100), latencyMs: clean(latencyMs, 600_000),
                            load1: clean(load1, 1_000_000), swap: clean(swap, 100),
                            date: date)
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
        try c.encode(disk, forKey: .disk)
        try c.encode(latencyMs, forKey: .latencyMs)
        try c.encode(load1, forKey: .load1)
        try c.encode(swap, forKey: .swap)
    }
}

// MARK: - Tailscale（Agent 上报 tailscale 字段）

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

    var allPeers: [TailscalePeer] { (selfPeer.map { [$0] } ?? []) + peers }
    var totalCount: Int { peers.count + (selfPeer == nil ? 0 : 1) }
    var isEmpty: Bool { selfPeer == nil && peers.isEmpty }
}

// MARK: - 旧数据容错解码

/// 逐元素容错：数组/字典里单个元素坏了只丢它一个，
/// 不让整组服务器/历史解码失败被种子数据覆盖。
struct LossyDecodable<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

enum StoredDataBackup {
    /// 解码丢弃/失败时先备份再允许覆盖，坏数据不被新保存冲掉。
    /// 备份前必须脱敏：旧 JSON 可能含明文 token / URL 夹带凭据，
    /// 原样复制等于把明文凭据永久留在 UserDefaults。
    static func preserve(_ data: Data, forKey key: String) {
        let clean = sanitized(data)
        let backupKey = key + ".backup"
        if UserDefaults.standard.data(forKey: backupKey) != clean {
            UserDefaults.standard.set(clean, forKey: backupKey)
        }
    }

    /// 清掉已存在的旧备份里的明文凭据（旧版原样复制的）。
    static func scrubExisting(forKey key: String) {
        let backupKey = key + ".backup"
        guard let data = UserDefaults.standard.data(forKey: backupKey) else { return }
        let clean = sanitized(data)
        if clean != data { UserDefaults.standard.set(clean, forKey: backupKey) }
    }

    static func sanitized(_ data: Data) -> Data {
        guard JSONGuard.isSafe(data),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            // 解析不了就不留原文（可能夹凭据），只留占位说明。
            return Data("{\"backup\":\"unparseable, credentials withheld\"}".utf8)
        }
        func scrub(_ value: Any) -> Any {
            switch value {
            case let dict as [String: Any]:
                var out: [String: Any] = [:]
                for (k, v) in dict {
                    let lower = k.lowercased()
                    if ["token", "key", "api_key", "apikey", "password",
                        "passwd", "secret", "auth", "access_token",
                        "x-api-key", "x-key", "authorization"].contains(lower) {
                        continue
                    }
                    out[k] = scrub(v)
                }
                return out
            case let list as [Any]:
                return list.map(scrub)
            case let text as String:
                return URLCredentials.stripURLCredentials(text)
            default:
                return value
            }
        }
        return (try? JSONSerialization.data(withJSONObject: scrub(obj))) ?? Data()
    }
}
