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
        let fields = [s.name, s.host, s.group, s.url, s.kind.rawValue]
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

enum AlertEngine {
    /// 当前命中的告警文案；离线时只报离线，不叠加阈值噪音。
    static func messages(server s: ServerNode, metrics m: Metrics) -> [String] {
        guard s.alertsEnabled else { return [] }
        if !m.online { return ["离线"] }
        var msgs: [String] = []
        if let v = m.cpu, v > s.cpuAlert { msgs.append("CPU \(Int(v))%") }
        if let v = m.memory, v > s.memAlert { msgs.append("内存 \(Int(v))%") }
        if let v = m.disk, v > s.diskAlert { msgs.append("磁盘 \(Int(v))%") }
        if s.swapAlert > 0, let v = m.swap, v > s.swapAlert { msgs.append("Swap \(Int(v))%") }
        if s.loadAlert > 0, let v = m.load1, v > s.loadAlert {
            msgs.append("负载 \(String(format: "%.2f", v))")
        }
        if s.latencyAlertMs > 0, let v = m.latencyMs, v > Double(s.latencyAlertMs) {
            msgs.append("延迟 \(Int(v)) ms")
        }
        if s.trafficQuotaGB > 0, let total = m.trafficTotal {
            let usedGB = total / 1073741824
            if usedGB > s.trafficQuotaGB {
                msgs.append("流量超额 \(String(format: "%.1f", usedGB))/\(Int(s.trafficQuotaGB)) GB")
            } else if usedGB > s.trafficQuotaGB * 0.9 {
                msgs.append("流量已用 90%")
            }
        }
        return msgs
    }
}

// MARK: - 历史数据保留策略

enum HistoryPolicy {
    static let maxAgeDays = 7.0
    static let maxPoints = 480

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
                       os: str(d, ["os", "platform", "system"]),
                       message: str(d, ["message", "msg"]))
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
        var text = s.url.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { text = "https://\(s.host.trimmingCharacters(in: .whitespaces))" }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        if s.kind == .nezha && !text.contains("/api/") { text += "/api/v1/server/list" }
        if s.kind == .komari && !text.contains("/api/") { text += "/api/nodes" }
        if s.kind == .beszel && !text.contains("/api/") { text += "/api/collections/systems/records" }
        guard let u = URL(string: text), u.host != nil else { throw URLError(.badURL) }
        return u
    }
}
