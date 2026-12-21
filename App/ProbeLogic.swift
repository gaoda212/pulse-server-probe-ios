import Foundation

// MARK: - 格式化（纯函数，可单测）

func pct(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "—" }

func rate(_ v: Double?) -> String {
    guard let v, v > 0 else { return v == nil ? "—" : "0 B/s" }
    if v >= 1073741824 { return String(format: "%.2f GB/s", v / 1073741824) }
    if v >= 1048576 { return String(format: "%.1f MB/s", v / 1048576) }
    if v >= 1024 { return String(format: "%.0f KB/s", v / 1024) }
    return "\(Int(v)) B/s"
}

func bytes(_ v: Double?) -> String {
    guard let v, v > 0 else { return v == nil ? "—" : "0 B" }
    if v >= 1099511627776 { return String(format: "%.2f TB", v / 1099511627776) }
    if v >= 1073741824 { return String(format: "%.1f GB", v / 1073741824) }
    if v >= 1048576 { return String(format: "%.0f MB", v / 1048576) }
    if v >= 1024 { return String(format: "%.0f KB", v / 1024) }
    return "\(Int(v)) B"
}

func formatUptime(_ seconds: Double?) -> String {
    guard let seconds, seconds > 0 else { return "—" }
    let total = Int(seconds)
    let days = total / 86400, hours = (total % 86400) / 3600, minutes = (total % 3600) / 60
    if days > 0 { return "\(days) 天 \(hours) 小时" }
    if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
    return "\(max(minutes, 1)) 分"
}

// MARK: - 搜索 / 排序 / 分组

enum ServerSearch {
    /// 空格分词、全部命中才算匹配；字段含名称/主机/分组/URL/类型。
    static func matches(_ s: ServerNode, query: String) -> Bool {
        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if tokens.isEmpty { return true }
        let fields = [s.name, s.host, s.group, s.region, s.tags, s.currency, s.url, s.kind.rawValue]
        return tokens.allSatisfy { token in
            fields.contains { $0.localizedCaseInsensitiveContains(token) }
        }
    }
}

enum ServerSort: String, CaseIterable, Identifiable {
    case name = "名称"
    case onlineFirst = "在线优先"
    case cpu = "CPU 高→低"
    case memory = "内存高→低"
    case disk = "磁盘高→低"
    case latency = "延迟低→高"
    case expiry = "到期近→远"
    case traffic = "流量多→少"
    var id: String { rawValue }

    func sorted(_ servers: [ServerNode], metrics: [UUID: Metrics]) -> [ServerNode] {
        func byName(_ a: ServerNode, _ b: ServerNode) -> Bool {
            a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        switch self {
        case .name:
            return servers.sorted(by: byName)
        case .onlineFirst:
            return servers.sorted {
                let a = metrics[$0.id]?.online == true, b = metrics[$1.id]?.online == true
                return a == b ? byName($0, $1) : a
            }
        case .cpu, .memory, .disk, .traffic:
            func value(_ s: ServerNode) -> Double {
                let m = metrics[s.id]
                switch self {
                case .cpu: return m?.cpu ?? -1
                case .memory: return m?.memory ?? -1
                case .disk: return m?.disk ?? -1
                default: return m?.trafficTotal ?? -1
                }
            }
            return servers.sorted { value($0) == value($1) ? byName($0, $1) : value($0) > value($1) }
        case .latency:
            return servers.sorted {
                let a = metrics[$0.id]?.latencyMs ?? .greatestFiniteMagnitude
                let b = metrics[$1.id]?.latencyMs ?? .greatestFiniteMagnitude
                return a == b ? byName($0, $1) : a < b
            }
        case .expiry:
            return servers.sorted {
                let a = $0.daysToExpiry ?? Int.max, b = $1.daysToExpiry ?? Int.max
                return a == b ? byName($0, $1) : a < b
            }
        }
    }
}

struct ServerGroup: Identifiable {
    var name: String
    var servers: [ServerNode]
    var id: String { name }
}

enum ServerGrouping {
    /// 按分组名排序返回；空分组归到「默认」。
    static func groups(_ servers: [ServerNode]) -> [ServerGroup] {
        var map: [String: [ServerNode]] = [:]
        for s in servers {
            let key = s.group.trimmingCharacters(in: .whitespaces).isEmpty ? "默认" : s.group
            map[key, default: []].append(s)
        }
        return map.keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { ServerGroup(name: $0, servers: map[$0] ?? []) }
    }
}

// MARK: - 校验

extension ServerNode {
    /// 保存前校验；空数组 = 可保存。
    var validationIssues: [String] {
        var issues: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { issues.append("名称不能为空") }
        let hasHost = !host.trimmingCharacters(in: .whitespaces).isEmpty
        let hasURL = !url.trimmingCharacters(in: .whitespaces).isEmpty
        switch kind {
        case .tcpPing:
            if !hasHost { issues.append("TCP 探活需要填主机 / IP") }
        case .httpPing, .customJSON, .nezha, .komari, .beszel:
            if !hasHost && !hasURL { issues.append("主机 / IP 与 URL 至少填一个") }
        }
        if hasURL {
            var text = url.trimmingCharacters(in: .whitespaces)
            if !text.contains("://") { text = "https://" + text }
            if URL(string: text)?.host == nil { issues.append("URL 格式不对") }
        }
        if !(1...65535).contains(port) { issues.append("TCP 端口要在 1–65535") }
        if !(1...65535).contains(sshPort) { issues.append("SSH 端口要在 1–65535") }
        if trafficQuotaGB < 0 { issues.append("流量配额不能为负") }
        return issues
    }
}

// MARK: - 告警判定

/// 一条命中的告警。key 是稳定类别（不含数值），防抖计数按 key 走，
/// 否则 CPU 95%→96% 会被当成新告警反复计数/通知。
struct AlertIssue: Equatable {
    var key: String
    var message: String
    var label: String {
        switch key {
        case "offline": return "离线"
        case "cpu": return "CPU"
        case "memory": return "内存"
        case "disk": return "磁盘"
        case "swap": return "Swap"
        case "load": return "负载"
        case "latency": return "延迟"
        case "traffic": return "流量"
        default: return key
        }
    }
}

enum AlertEngine {
    /// 当前命中的告警；离线时只报离线，不叠加阈值噪音。
    static func issues(server s: ServerNode, metrics m: Metrics) -> [AlertIssue] {
        guard s.alertsEnabled else { return [] }
        if !m.online { return [AlertIssue(key: "offline", message: "离线")] }
        var out: [AlertIssue] = []
        if let v = m.cpu, v > s.cpuAlert { out.append(.init(key: "cpu", message: "CPU \(Int(v))%")) }
        if let v = m.memory, v > s.memAlert { out.append(.init(key: "memory", message: "内存 \(Int(v))%")) }
        if let v = m.disk, v > s.diskAlert { out.append(.init(key: "disk", message: "磁盘 \(Int(v))%")) }
        if s.swapAlert > 0, let v = m.swap, v > s.swapAlert { out.append(.init(key: "swap", message: "Swap \(Int(v))%")) }
        if s.loadAlert > 0, let v = m.load1, v > s.loadAlert {
            out.append(.init(key: "load", message: "负载 \(String(format: "%.2f", v))"))
        }
        if s.latencyAlertMs > 0, let v = m.latencyMs, v > Double(s.latencyAlertMs) {
            out.append(.init(key: "latency", message: "延迟 \(Int(v)) ms"))
        }
        if s.trafficQuotaGB > 0, let total = m.trafficTotal {
            let usedGB = total / 1073741824
            if usedGB > s.trafficQuotaGB {
                out.append(.init(key: "traffic",
                                 message: "流量超额 \(String(format: "%.1f", usedGB))/\(Int(s.trafficQuotaGB)) GB"))
            } else if usedGB > s.trafficQuotaGB * 0.9 {
                out.append(.init(key: "traffic", message: "流量已用 90%"))
            }
        }
        return out
    }

    static func messages(server s: ServerNode, metrics m: Metrics) -> [String] {
        issues(server: s, metrics: m).map(\.message)
    }
}

/// 告警防抖：同一问题连续命中 N 次才通知，恢复也要连续 N 次未命中才通知恢复。
/// 中途抖一下（命中→未命中→命中）计数清零，不会刷屏；已通知的问题不重复通知。
/// 状态可 Codable 持久化，后台巡检跨进程启动也接着计数。
struct AlertDebouncer: Codable, Equatable {
    var pending: [String: Int] = [:]    // 未通知、正在累计命中的 key
    var active: [String] = []           // 已通知、尚未恢复的 key
    var recovering: [String: Int] = [:] // 已通知、正在累计恢复的 key

    struct Events: Equatable {
        var triggered: [AlertIssue] = []  // 本轮新达到 N 次、该发告警通知的
        var recovered: [AlertIssue] = []  // 本轮恢复达到 N 次、该发恢复通知的
    }

    mutating func process(issues: [AlertIssue], confirmCount: Int) -> Events {
        let need = max(confirmCount, 1)
        var events = Events()
        let currentKeys = Set(issues.map(\.key))
        let isOffline = currentKeys.contains("offline")

        for issue in issues {
            recovering[issue.key] = nil
            if active.contains(issue.key) { continue }
            let count = (pending[issue.key] ?? 0) + 1
            if count >= need {
                pending[issue.key] = nil
                active.append(issue.key)
                events.triggered.append(issue)
            } else {
                pending[issue.key] = count
            }
        }
        // 未命中的 key：未通知的清零（抖动不累计）；已通知的累计恢复。
        // 离线时阈值指标未知，不给阈值类累计恢复，免得离线期间误报「CPU 已恢复」。
        for key in Array(pending.keys) where !currentKeys.contains(key) {
            pending[key] = nil
        }
        for key in Array(active) where !currentKeys.contains(key) {
            if isOffline && key != "offline" { continue }
            let count = (recovering[key] ?? 0) + 1
            if count >= need {
                recovering[key] = nil
                active.removeAll { $0 == key }
                events.recovered.append(AlertIssue(key: key, message: ""))
            } else {
                recovering[key] = count
            }
        }
        return events
    }

    mutating func reset() { pending = [:]; active = []; recovering = [:] }
}

// MARK: - 历史数据保留策略

enum HistoryPolicy {
    static let maxAgeDays = 30.0
    static let maxPoints = 6000

    /// 按时间排序，丢掉超过保留期的点，再截到上限。离线零点由调用方不写入。
    static func prune(_ points: [HistoryPoint], now: Date = Date()) -> [HistoryPoint] {
        let cutoff = now.addingTimeInterval(-maxAgeDays * 86400)
        var kept = points.filter { $0.date >= cutoff }.sorted { $0.date < $1.date }
        if kept.count > maxPoints { kept.removeFirst(kept.count - maxPoints) }
        return kept
    }
}

// MARK: - 错误提示

enum FriendlyError {
    static func httpStatus(_ code: Int) -> String {
        switch code {
        case 401, 403: return "HTTP \(code)：鉴权失败，检查 Token"
        case 404: return "HTTP 404：接口不存在，检查 URL / 面板类型"
        case 429: return "HTTP 429：请求太频繁，稍后再试"
        case 500...599: return "HTTP \(code)：服务器内部错误"
        default: return "HTTP \(code)"
        }
    }

    static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "连接超时"
            case .cannotFindHost, .dnsLookupFailed: return "域名解析失败，检查主机 / URL"
            case .cannotConnectToHost: return "连不上主机，检查地址与端口"
            case .notConnectedToInternet, .networkConnectionLost: return "本机网络不可用"
            case .secureConnectionFailed, .serverCertificateUntrusted,
                 .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                return "TLS 证书校验失败"
            case .badURL, .unsupportedURL: return "URL 格式不对"
            case .badServerResponse: return "服务器响应异常"
            default: break
            }
        }
        let text = error.localizedDescription
        return text.isEmpty ? "请求失败" : text
    }
}

// MARK: - 指标解析（自建 agent / 哪吒 / Komari / Beszel 宽松字段）

enum MetricsParser {
    static func parse(data: Data, kind: ProbeKind, host: String) -> Metrics {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            return Metrics(online: true, message: "已连通（非 JSON）")
        }
        let dicts = collect(obj)
        let d = dicts.first {
            !host.isEmpty && str($0, ["name", "host", "hostname", "ipv4", "ip"])
                .localizedCaseInsensitiveContains(host)
        } ?? dicts.first ?? [:]
        func n(_ keys: [String]) -> Double? { num(d, keys) }
        func percent(_ value: Double?) -> Double? {
            guard let value else { return nil }
            // 0–1 小数视为比例；恰好 1 视为 100%（与旧行为一致）
            return value <= 1 ? value * 100 : value
        }
        func ratioPercent(usedKeys: [String], totalKeys: [String]) -> Double? {
            guard let used = n(usedKeys), let total = n(totalKeys), total > 0 else { return nil }
            return used / total * 100
        }

        let cpu = percent(n(["cpu", "cpu_percent", "cpuPercent", "cpu_usage"]))
        var mem = percent(n(["memory", "mem", "memory_percent", "memPercent", "memoryPercent"]))
        if mem == nil {
            mem = ratioPercent(usedKeys: ["mem_used", "memory_used", "memUsed", "ram_used", "used"],
                               totalKeys: ["mem_total", "memory_total", "memTotal", "ram_total", "total"])
        }
        var disk = percent(n(["disk", "disk_percent", "diskPercent"]))
        if disk == nil {
            disk = ratioPercent(usedKeys: ["disk_used", "diskUsed"],
                                totalKeys: ["disk_total", "diskTotal"])
        }
        var swap = percent(n(["swap", "swap_percent", "swapPercent"]))
        if swap == nil {
            swap = ratioPercent(usedKeys: ["swap_used", "swapUsed"],
                                totalKeys: ["swap_total", "swapTotal"])
        }

        // 负载可能是 load1/load5/load15，也可能是 load: [1, 5, 15] 数组
        var load1 = n(["load1", "load_1"]), load5 = n(["load5", "load_5"]), load15 = n(["load15", "load_15"])
        if load1 == nil, let arr = d["load"] as? [Any] {
            let values = arr.compactMap { ($0 as? NSNumber)?.doubleValue }
            if values.count > 0 { load1 = values[0] }
            if values.count > 1 { load5 = values[1] }
            if values.count > 2 { load15 = values[2] }
        }
        if load1 == nil { load1 = n(["load"]) }

        let online: Bool
        if let b = d["online"] as? Bool { online = b }
        else if let b = d["is_online"] as? Bool { online = b }
        else if let v = n(["online"]) { online = v != 0 }
        else {
            let st = str(d, ["status"]).lowercased()
            online = st.isEmpty || ["up", "online", "running", "ok"].contains(st)
        }
        return Metrics(online: online, cpu: cpu, memory: mem, disk: disk,
                       load1: load1, load5: load5, load15: load15,
                       netIn: n(["net_in", "network_in", "netIn", "rx", "download", "in_speed", "down", "recv_speed"]),
                       netOut: n(["net_out", "network_out", "netOut", "tx", "upload", "out_speed", "up", "send_speed"]),
                       trafficIn: n(["traffic_in", "total_in", "net_total_in", "rx_total", "download_total", "totalDown", "traffic_down"]),
                       trafficOut: n(["traffic_out", "total_out", "net_total_out", "tx_total", "upload_total", "totalUp", "traffic_up"]),
                       swap: swap,
                       processCount: n(["process_count", "processes", "process", "tcp", "connections"]),
                       uptime: n(["uptime", "up_time"]),
                       os: str(d, ["os", "platform", "system", "os_name"]),
                       message: str(d, ["message", "msg"]),
                       hostname: str(d, ["hostname", "host_name"]),
                       cpuModel: str(d, ["cpu_model", "cpuModel", "cpu_name", "processor"]),
                       cpuCores: n(["cpu_cores", "cpuCores", "cores", "cpu_count"]),
                       kernel: str(d, ["kernel", "kernel_version"]),
                       arch: str(d, ["arch", "architecture", "machine"]),
                       virtualization: str(d, ["virtualization", "virt", "hypervisor"]),
                       gpu: str(d, ["gpu", "gpu_model", "gpu_name"]),
                       memUsed: n(["mem_used", "memory_used", "memUsed", "ram_used"]),
                       memTotal: n(["mem_total", "memory_total", "memTotal", "ram_total"]),
                       diskUsed: n(["disk_used", "diskUsed"]),
                       diskTotal: n(["disk_total", "diskTotal"]),
                       swapUsed: n(["swap_used", "swapUsed"]),
                       swapTotal: n(["swap_total", "swapTotal"]),
                       connections: n(["connections", "tcp_connections", "conn_count"]))
    }

    static func collect(_ o: Any) -> [[String: Any]] {
        if let d = o as? [String: Any] {
            for k in ["data", "servers", "nodes", "items", "result", "list"] {
                if let v = d[k] {
                    let r = collect(v)
                    if !r.isEmpty { return r }
                }
            }
            var merged = d
            for k in ["state", "host", "info", "stats", "metrics", "ram", "memory_info",
                      "disk_info", "network", "cpu_info", "load_info", "swap_info"] {
                if let sub = d[k] as? [String: Any] {
                    for (a, b) in sub where merged[a] == nil { merged[a] = b }
                }
            }
            return [merged]
        }
        if let a = o as? [Any] { return a.flatMap { collect($0) } }
        return []
    }

    static func num(_ d: [String: Any], _ keys: [String]) -> Double? {
        for k in keys {
            if let v = d[k] as? NSNumber { return v.doubleValue }
            if let s = d[k] as? String, let v = Double(s) { return v }
        }
        return nil
    }

    static func str(_ d: [String: Any], _ keys: [String]) -> String {
        for k in keys { if let s = d[k] as? String { return s } }
        return ""
    }
}

// MARK: - 配置导入 / 导出

/// 备份文件格式。含 Token，导出时 UI 须提醒用户妥善保管。
struct ConfigBackup: Codable {
    var version = 1
    var exportedAt = Date()
    var sites: [Site] = []
    var servers: [ServerNode] = []
    var intervalSec: Double?
    var backgroundAlerts: Bool?
    /// 告警防抖连续命中次数（旧备份没有此字段，解码为 nil 不覆盖现有设置）。
    var alertConfirmCount: Int?

    enum CodingKeys: String, CodingKey {
        case version, exportedAt, sites, servers, intervalSec, backgroundAlerts, alertConfirmCount
    }
    init(version: Int = 1, exportedAt: Date = Date(), sites: [Site] = [], servers: [ServerNode] = [],
         intervalSec: Double? = nil, backgroundAlerts: Bool? = nil, alertConfirmCount: Int? = nil) {
        self.version = version
        self.exportedAt = exportedAt
        self.sites = sites
        self.servers = servers
        self.intervalSec = intervalSec
        self.backgroundAlerts = backgroundAlerts
        self.alertConfirmCount = alertConfirmCount
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        sites = try c.decodeIfPresent([Site].self, forKey: .sites) ?? []
        servers = try c.decodeIfPresent([ServerNode].self, forKey: .servers) ?? []
        intervalSec = try c.decodeIfPresent(Double.self, forKey: .intervalSec)
        backgroundAlerts = try c.decodeIfPresent(Bool.self, forKey: .backgroundAlerts)
        alertConfirmCount = try c.decodeIfPresent(Int.self, forKey: .alertConfirmCount)
    }

    func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    static func decode(from text: String) throws -> ConfigBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = text.data(using: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        return try decoder.decode(ConfigBackup.self, from: data)
    }

    struct MergeResult {
        var sites: [Site]
        var servers: [ServerNode]
        var addedSites = 0
        var addedServers = 0
        var skippedServers = 0
    }

    /// 合并导入：站点按名称+地址去重，服务器按名称+主机+URL+类型去重；
    /// 导入的服务器换新 id，避免与现有历史数据串台。
    func merged(into existingSites: [Site], servers existingServers: [ServerNode]) -> MergeResult {
        var result = MergeResult(sites: existingSites, servers: existingServers)
        var siteMap: [UUID: UUID] = [:]
        for site in sites {
            if let found = result.sites.first(where: { $0.name == site.name && $0.baseURL == site.baseURL }) {
                siteMap[site.id] = found.id
            } else {
                var copy = site
                copy.id = UUID()
                siteMap[site.id] = copy.id
                result.sites.append(copy)
                result.addedSites += 1
            }
        }
        func key(_ s: ServerNode) -> String {
            [s.name, s.host, s.url, s.kind.rawValue].joined(separator: "|").lowercased()
        }
        var known = Set(result.servers.map(key))
        for server in servers {
            if known.contains(key(server)) {
                result.skippedServers += 1
                continue
            }
            var copy = server
            copy.id = UUID()
            if let old = server.siteID, let mapped = siteMap[old] {
                copy.siteID = mapped
            } else if copy.siteID == nil || !result.sites.contains(where: { $0.id == copy.siteID }) {
                copy.siteID = result.sites.first?.id
            }
            known.insert(key(copy))
            result.servers.append(copy)
            result.addedServers += 1
        }
        return result
    }
}

// MARK: - 接口 URL 拼装

enum ProbeURL {
    /// 面板只填域名时自动补常见接口；尾斜杠先去掉避免双斜杠。
    static func build(_ s: ServerNode) throws -> URL {
        try build(kind: s.kind, urlText: s.url, host: s.host)
    }

    static func build(kind: ProbeKind, urlText: String, host: String) throws -> URL {
        var text = urlText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { text = "https://\(host.trimmingCharacters(in: .whitespaces))" }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        if kind == .nezha && !text.contains("/api/") { text += "/api/v1/server/list" }
        if kind == .komari && !text.contains("/api/") { text += "/api/nodes" }
        if kind == .beszel && !text.contains("/api/") { text += "/api/collections/systems/records" }
        guard let u = URL(string: text), u.host != nil else { throw URLError(.badURL) }
        return u
    }

    /// 面板根地址（导入节点时存到每台服务器的 url 上，刷新时再补接口路径）。
    static func panelBase(_ urlText: String) -> String {
        var text = urlText.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty && !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        for suffix in ["/api/v1/server/list", "/api/nodes", "/api/collections/systems/records"] {
            if text.hasSuffix(suffix) { text.removeLast(suffix.count) }
        }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

// MARK: - 历史 CSV 导出

enum HistoryCSV {
    static let header = "timestamp_iso8601,server,cpu_percent,memory_percent,disk_percent,"
        + "net_in_bps,net_out_bps,traffic_in_bytes,traffic_out_bytes,latency_ms"

    static func escape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    private static func num(_ v: Double) -> String {
        v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(format: "%.3f", v)
    }

    /// 一台或多台服务器的历史合并成一张表，按时间排序。
    /// 历史点只存了这些指标（负载/Swap 当时没落历史），CSV 不编造没有的列。
    static func make(rows: [(serverName: String, points: [HistoryPoint])]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var lines = [header]
        let flat = rows.flatMap { row in row.points.map { (row.serverName, $0) } }
            .sorted { $0.1.date < $1.1.date }
        for (name, p) in flat {
            lines.append([
                formatter.string(from: p.date), escape(name),
                num(p.cpu), num(p.memory), num(p.disk),
                num(p.netIn), num(p.netOut),
                num(p.trafficIn), num(p.trafficOut), num(p.latencyMs),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - 面板多节点自动发现导入

struct DiscoveredNode: Identifiable, Equatable {
    var name: String
    var host: String
    var group: String
    var online: Bool?
    var id: String { (host.isEmpty ? name : host).lowercased() + "|" + name.lowercased() }
}

enum PanelDiscovery {
    /// 从哪吒 / Komari / Beszel 面板接口返回里抽节点列表，字段宽松匹配。
    static func parse(data: Data, kind: ProbeKind) -> [DiscoveredNode] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var seen = Set<String>()
        var out: [DiscoveredNode] = []
        for d in MetricsParser.collect(obj) {
            let name = MetricsParser.str(d, ["name", "hostname", "title", "display_name"])
            var host = MetricsParser.str(d, ["ipv4", "ip", "host", "address", "ipv6"])
            // host 字段有时是面板给的状态对象合并残留或带端口的地址，去掉端口
            if host.contains("://") { host = URL(string: host)?.host ?? host }
            if name.isEmpty && host.isEmpty { continue }
            let group = MetricsParser.str(d, ["group", "tag", "region", "location", "category"])
            let online: Bool?
            if let b = d["online"] as? Bool { online = b }
            else if let b = d["is_online"] as? Bool { online = b }
            else {
                let st = MetricsParser.str(d, ["status"]).lowercased()
                online = st.isEmpty ? nil : ["up", "online", "running", "ok"].contains(st)
            }
            let node = DiscoveredNode(name: name.isEmpty ? host : name, host: host,
                                      group: group, online: online)
            if seen.insert(node.id).inserted { out.append(node) }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    struct ImportResult {
        var servers: [ServerNode]
        var added = 0
        var skipped = 0
    }

    /// 勾选的节点批量变成服务器：url 存面板根地址、host 存节点地址（没地址用名称，
    /// 刷新时靠名称匹配面板返回）；与已有同类型+同面板+同节点去重。
    static func makeServers(nodes: [DiscoveredNode], kind: ProbeKind, panelURL: String,
                            token: String, siteID: UUID?,
                            existing: [ServerNode]) -> ImportResult {
        let base = ProbeURL.panelBase(panelURL)
        func key(kind: ProbeKind, url: String, identity: String) -> String {
            [kind.rawValue, ProbeURL.panelBase(url), identity].joined(separator: "|").lowercased()
        }
        var known = Set(existing.map {
            key(kind: $0.kind, url: $0.url, identity: $0.host.isEmpty ? $0.name : $0.host)
        })
        var result = ImportResult(servers: existing)
        for node in nodes {
            let identity = node.host.isEmpty ? node.name : node.host
            let k = key(kind: kind, url: base, identity: identity)
            if known.contains(k) { result.skipped += 1; continue }
            var s = ServerNode(name: node.name)
            s.siteID = siteID
            s.kind = kind
            s.url = base
            s.token = token
            s.host = identity
            if !node.group.isEmpty { s.group = node.group }
            known.insert(k)
            result.servers.append(s)
            result.added += 1
        }
        return result
    }
}


// MARK: - Komari 式历史范围 / 聚合 / 账期（纯函数，可单测）

enum HistoryRange: String, CaseIterable, Identifiable {
    case m10 = "10分钟", h1 = "1小时", h6 = "6小时", d1 = "24小时", d7 = "7天", d30 = "30天", all = "全部"
    var id: String { rawValue }
    var seconds: Double? {
        switch self {
        case .m10: return 600; case .h1: return 3600; case .h6: return 21600
        case .d1: return 86400; case .d7: return 604800; case .d30: return 2592000; case .all: return nil
        }
    }
    func filter(_ points: [HistoryPoint], now: Date = Date()) -> [HistoryPoint] {
        guard let seconds else { return points }
        return points.filter { $0.date >= now.addingTimeInterval(-seconds) }
    }
}

enum ChartAggregation: String, CaseIterable, Identifiable {
    case raw = "原始", average = "平均", p95 = "P95", ewma = "EWMA平滑"
    var id: String { rawValue }
}

enum HistoryStats {
    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        let v = values.sorted()
        guard !v.isEmpty else { return nil }
        let idx = min(v.count - 1, max(0, Int((p * Double(v.count)).rounded(.up)) - 1))
        return v[idx]
    }
    /// 把点聚合到最多 maxBuckets 个桶；average/p95 按桶，ewma 逐点平滑后抽稀。
    static func aggregate(_ points: [HistoryPoint], mode: ChartAggregation,
                          maxBuckets: Int = 120) -> [HistoryPoint] {
        let pts = points.sorted { $0.date < $1.date }
        if mode == .ewma {
            var out: [HistoryPoint] = []
            var cpu: Double?, mem: Double?, netIn: Double?, netOut: Double?, lat: Double?
            func smooth(_ old: Double?, _ v: Double) -> Double { old.map { $0 * 0.75 + v * 0.25 } ?? v }
            for p in pts {
                cpu = smooth(cpu, p.cpu); mem = smooth(mem, p.memory)
                netIn = smooth(netIn, p.netIn); netOut = smooth(netOut, p.netOut); lat = smooth(lat, p.latencyMs)
                out.append(HistoryPoint(cpu: cpu!, memory: mem!, netIn: netIn!, netOut: netOut!,
                                        trafficIn: p.trafficIn, trafficOut: p.trafficOut,
                                        disk: p.disk, latencyMs: lat!, load1: p.load1, swap: p.swap, date: p.date))
            }
            return downsample(out, maxBuckets: maxBuckets)
        }
        if mode == .raw || pts.count <= maxBuckets { return downsample(pts, maxBuckets: maxBuckets) }
        let bucketSize = Int(ceil(Double(pts.count) / Double(maxBuckets)))
        var out: [HistoryPoint] = []
        for start in stride(from: 0, to: pts.count, by: bucketSize) {
            let bucket = Array(pts[start..<min(start + bucketSize, pts.count)])
            func pick(_ key: KeyPath<HistoryPoint, Double>) -> Double {
                let vals = bucket.map { $0[keyPath: key] }
                return mode == .p95 ? (percentile(vals, 0.95) ?? 0)
                                    : vals.reduce(0, +) / Double(max(vals.count, 1))
            }
            let last = bucket[bucket.count - 1]
            out.append(HistoryPoint(cpu: pick(\.cpu), memory: pick(\.memory),
                                    netIn: pick(\.netIn), netOut: pick(\.netOut),
                                    trafficIn: last.trafficIn, trafficOut: last.trafficOut,
                                    disk: pick(\.disk), latencyMs: pick(\.latencyMs),
                                    load1: pick(\.load1), swap: pick(\.swap), date: last.date))
        }
        return out
    }
    static func downsample(_ pts: [HistoryPoint], maxBuckets: Int) -> [HistoryPoint] {
        guard pts.count > maxBuckets, maxBuckets > 1 else { return pts }
        let step = Double(pts.count - 1) / Double(maxBuckets - 1)
        return (0..<maxBuckets).map { pts[Int((Double($0) * step).rounded())] }
    }
    static func summary(_ values: [Double]) -> (min: Double, avg: Double, p95: Double, max: Double)? {
        guard !values.isEmpty else { return nil }
        return (values.min()!, values.reduce(0, +) / Double(values.count),
                percentile(values, 0.95) ?? 0, values.max()!)
    }
}

extension ServerNode {
    /// 月均成本（按账期折算），没填价格返回 nil。
    var monthlyCost: Double? {
        guard price > 0, billingCycleDays > 0 else { return nil }
        return price * 30.0 / Double(billingCycleDays)
    }
    var priceText: String? {
        guard price > 0 else { return nil }
        let cycle = billingCycleDays == 30 ? "月" : billingCycleDays == 365 ? "年" : "\(billingCycleDays)天"
        return "\(currency) \(String(format: "%.2f", price))/\(cycle)"
    }
    /// 流量重置倒计时天数。
    func daysToTrafficReset(now: Date = Date()) -> Int {
        let cal = Calendar.current
        let today = cal.component(.day, from: now)
        if today < trafficResetDay { return trafficResetDay - today }
        let range = cal.range(of: .day, in: .month, for: now)?.count ?? 30
        return range - today + trafficResetDay
    }
}

// MARK: - SSH wire 编解码（纯函数，SSHClient 用）

enum SSHWire {
    static func uint32(_ v: UInt32) -> Data {
        Data([UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)])
    }
    static func string(_ data: Data) -> Data { uint32(UInt32(data.count)) + data }
    static func string(_ text: String) -> Data { string(Data(text.utf8)) }
    static func boolean(_ b: Bool) -> Data { Data([b ? 1 : 0]) }
    /// mpint：大端无符号整数的二补数编码，最高位为 1 时补 0x00；全零编码为空串。
    static func mpint(_ bytes: Data) -> Data {
        var b = [UInt8](bytes)
        while b.count > 1 && b.first == 0 { b.removeFirst() }
        if b.allSatisfy({ $0 == 0 }) { return string(Data()) }
        if let first = b.first, first & 0x80 != 0 { b.insert(0, at: 0) }
        return string(Data(b))
    }
    /// 明文包 padding 长度：总长（4 字节长度 + 包体）对齐 8，padding 至少 4。
    static func plainPadding(payloadLength: Int) -> Int {
        var pad = 8 - ((4 + 1 + payloadLength) % 8)
        if pad < 4 { pad += 8 }
        return pad
    }
    /// AES-GCM 包 padding：被加密部分（1 + payload + padding）对齐 16，padding 至少 4。
    static func gcmPadding(payloadLength: Int) -> Int {
        var pad = 16 - ((1 + payloadLength) % 16)
        if pad < 4 { pad += 16 }
        return pad
    }
}

struct SSHReader {
    var data: Data
    var offset = 0
    var remaining: Int { data.count - offset }
    mutating func byte() -> UInt8? {
        guard offset < data.count else { return nil }
        defer { offset += 1 }
        return data[data.startIndex + offset]
    }
    mutating func uint32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        let b = [UInt8](data.dropFirst(offset).prefix(4))
        offset += 4
        return (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
    }
    mutating func boolean() -> Bool { (byte() ?? 0) != 0 }
    mutating func stringData() -> Data? {
        guard let len = uint32(), remaining >= Int(len) else { return nil }
        let out = data.dropFirst(offset).prefix(Int(len))
        offset += Int(len)
        return Data(out)
    }
    mutating func string() -> String? {
        stringData().map { String(decoding: $0, as: UTF8.self) }
    }
}

// MARK: - 终端输出简化渲染

enum ANSITerminal {
    /// 不是完整 VT 模拟器：剥掉 CSI/OSC 转义、处理退格与回车，够看普通 shell 输出；
    /// vim/htop 这类全屏程序会花屏，UI 里已如实标注。
    static func sanitize(_ text: String) -> String {
        var out: [Character] = []
        var chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\u{1B}", i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "[" { // CSI：到 0x40–0x7E 结尾
                    i += 2
                    while i < chars.count && !(0x40...0x7E).contains(chars[i].unicodeScalars.first?.value ?? 0) { i += 1 }
                    i += 1
                    continue
                }
                if next == "]" { // OSC：到 BEL 或 ESC \
                    i += 2
                    while i < chars.count && chars[i] != "\u{07}" {
                        if chars[i] == "\u{1B}", i + 1 < chars.count, chars[i + 1] == "\\" { i += 1; break }
                        i += 1
                    }
                    i += 1
                    continue
                }
                i += 2 // 其他 ESC + 单字符
                continue
            }
            if c == "\r\n" { // Swift 里 \r\n 是一个 Character
                out.append("\n")
                i += 1
                continue
            }
            if c == "\r" {
                if i + 1 < chars.count && chars[i + 1] == "\n" { i += 1; continue }
                if out.last != "\n" && !out.isEmpty { out.append("\n") }
                i += 1
                continue
            }
            if c == "\u{08}" { // 退格
                if !out.isEmpty && out.last != "\n" { out.removeLast() }
                i += 1
                continue
            }
            if c == "\u{07}" { i += 1; continue }
            out.append(c)
            i += 1
        }
        chars = out
        return String(chars)
    }
}
