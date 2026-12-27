import Foundation

// MARK: - 格式化（纯函数，可单测）

func pct(_ v: Double?) -> String {
    // 异常值（NaN/超大）不能让 Int 转换崩掉界面。
    guard let v, v.isFinite else { return "—" }
    return "\(Int(min(max(v, 0), 100).rounded()))%"
}

func rate(_ v: Double?) -> String {
    guard let v, v.isFinite, v > 0 else { return v == nil ? "—" : "0 B/s" }
    if v >= 1073741824 { return String(format: "%.2f GB/s", v / 1073741824) }
    if v >= 1048576 { return String(format: "%.1f MB/s", v / 1048576) }
    if v >= 1024 { return String(format: "%.0f KB/s", v / 1024) }
    return "\(Int(v)) B/s"
}

func bytes(_ v: Double?) -> String {
    guard let v, v.isFinite, v > 0 else { return v == nil ? "—" : "0 B" }
    if v >= 1099511627776 { return String(format: "%.2f TB", v / 1099511627776) }
    if v >= 1073741824 { return String(format: "%.1f GB", v / 1073741824) }
    if v >= 1048576 { return String(format: "%.0f MB", v / 1048576) }
    if v >= 1024 { return String(format: "%.0f KB", v / 1024) }
    return "\(Int(v)) B"
}

func formatUptime(_ seconds: Double?) -> String {
    guard let seconds, seconds.isFinite, seconds > 0 else { return "—" }
    let total = Int(min(seconds, 86400 * 36500))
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
                guard let m = metrics[s.id], m.online else { return -1 }
                switch self {
                case .cpu: return m.cpu ?? -1
                case .memory: return m.memory ?? -1
                case .disk: return m.disk ?? -1
                default: return m.trafficTotal ?? -1
                }
            }
            return servers.sorted { value($0) == value($1) ? byName($0, $1) : value($0) > value($1) }
        case .latency:
            return servers.sorted {
                // 离线/未测的延迟是失败耗时，不能排到最前面冒充最快。
                func value(_ s: ServerNode) -> Double {
                    guard let m = metrics[s.id], m.online else { return .greatestFiniteMagnitude }
                    return m.latencyMs ?? .greatestFiniteMagnitude
                }
                let a = value($0), b = value($1)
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
        case .httpPing, .customJSON:
            if !hasHost && !hasURL { issues.append("主机 / IP 与 URL 至少填一个") }
        }
        if hasURL || hasHost {
            // 与实际请求走同一套拼装校验，避免存进去才发现连不上；
            // 只允许 http/https，ftp:// 之类存了也请求不了。
            if (try? ProbeURL.build(self)) == nil { issues.append("URL / 主机格式不对") }
        }
        if kind == .tcpPing, hasHost, ProbeURL.hostOnly(host) == nil {
            issues.append("主机 / IP 格式不对")
        }
        if !(1...65535).contains(port) { issues.append("TCP 端口要在 1–65535") }
        if !(1...65535).contains(sshPort) { issues.append("SSH 端口要在 1–65535") }
        if trafficQuotaGB < 0 || !trafficQuotaGB.isFinite { issues.append("流量配额不能为负") }
        if price < 0 || !price.isFinite { issues.append("续费价格不能为负") }
        if !(1...31).contains(trafficResetDay) { issues.append("流量重置日要在 1–31") }
        if billingCycleDays <= 0 { issues.append("账期不对") }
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
    /// trafficUsageGB 是本账期已用流量（由调用方按历史基线算，见 TrafficQuota）；
    /// 传 nil 时退回累计流量。不能直接拿开机累计量比月配额，跑久了必误报。
    static func issues(server s: ServerNode, metrics m: Metrics,
                       trafficUsageGB: Double? = nil) -> [AlertIssue] {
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
        if s.trafficQuotaGB > 0, let usedGB = trafficUsageGB
            ?? m.trafficTotal.map({ $0 / 1073741824 }) {
            if usedGB > s.trafficQuotaGB {
                out.append(.init(key: "traffic",
                                 message: "流量超额 \(String(format: "%.1f", usedGB))/\(Int(s.trafficQuotaGB)) GB"))
            } else if usedGB > s.trafficQuotaGB * 0.9 {
                out.append(.init(key: "traffic", message: "流量已用 90%"))
            }
        }
        return out
    }

    static func messages(server s: ServerNode, metrics m: Metrics,
                         trafficUsageGB: Double? = nil) -> [String] {
        issues(server: s, metrics: m, trafficUsageGB: trafficUsageGB).map(\.message)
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
}

// MARK: - 历史数据保留策略

enum HistoryPolicy {
    static let maxAgeDays = 30.0
    static let maxPoints = 6000

    /// 按时间排序，丢掉超过保留期的点，再截到上限。离线零点由调用方不写入。
    static func prune(_ points: [HistoryPoint], now: Date = Date()) -> [HistoryPoint] {
        let cutoff = now.addingTimeInterval(-maxAgeDays * 86400)
        var kept = points.filter { $0.date >= cutoff }
        // 正常写入是追加、天然有序：有序时跳过全量排序
        // （每台至多 6000 点、每 15 秒一轮，主线程成本可省）。
        let alreadySorted = zip(kept, kept.dropFirst()).allSatisfy { $0.date <= $1.date }
        if !alreadySorted { kept.sort { $0.date < $1.date } }
        if kept.count > maxPoints { kept.removeFirst(kept.count - maxPoints) }
        return kept
    }
}

// MARK: - 错误提示

enum FriendlyError {
    static func httpStatus(_ code: Int) -> String {
        switch code {
        case 401, 403: return "HTTP \(code)：鉴权失败，检查 Token"
        case 404: return "HTTP 404：接口不存在，检查 Agent URL"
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

// MARK: - 指标解析（只解析自己的 Agent JSON，字段宽松）

enum MetricsParser {
    static func parse(data: Data, kind: ProbeKind, host: String) -> Metrics {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            return Metrics(online: false, message: "响应不是 Agent JSON，检查 Agent URL 是否填到 /metrics")
        }
        let dicts = collect(obj)
        let d = dicts.first {
            !host.isEmpty && str($0, ["name", "host", "hostname", "ipv4", "ip"])
                .localizedCaseInsensitiveContains(host)
        } ?? dicts.first ?? [:]
        func n(_ keys: [String]) -> Double? {
            guard let v = num(d, keys), v.isFinite else { return nil }
            return v
        }
        func nonNegative(_ keys: [String]) -> Double? { n(keys).map { max($0, 0) } }
        func percent(_ value: Double?) -> Double? {
            guard let value, value.isFinite else { return nil }
            // 自己的 Agent 返回的就是 0–100 百分比：0.8 是 0.8%，不能当比例放大成 80%。
            return min(max(value, 0), 100)
        }
        func ratioPercent(usedKeys: [String], totalKeys: [String]) -> Double? {
            guard let used = n(usedKeys), let total = n(totalKeys), total > 0 else { return nil }
            return percent(used / total * 100)
        }

        let cpu = percent(n(["cpu", "cpu_percent", "cpuPercent", "cpu_usage"]))
        var mem = percent(n(["memory", "mem", "memory_percent", "memPercent", "memoryPercent"]))
        if mem == nil {
            mem = ratioPercent(usedKeys: ["mem_used", "memory_used", "memUsed", "ram_used"],
                               totalKeys: ["mem_total", "memory_total", "memTotal", "ram_total"])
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
        load1 = load1.map { max($0, 0) }; load5 = load5.map { max($0, 0) }; load15 = load15.map { max($0, 0) }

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
                       netIn: nonNegative(["net_in", "network_in", "netIn", "rx", "download", "in_speed", "down", "recv_speed"]),
                       netOut: nonNegative(["net_out", "network_out", "netOut", "tx", "upload", "out_speed", "up", "send_speed"]),
                       trafficIn: nonNegative(["traffic_in", "total_in", "net_total_in", "rx_total", "download_total", "totalDown", "traffic_down"]),
                       trafficOut: nonNegative(["traffic_out", "total_out", "net_total_out", "tx_total", "upload_total", "totalUp", "traffic_up"]),
                       swap: swap,
                       processCount: nonNegative(["process_count", "processes", "process", "tcp", "connections"]),
                       uptime: nonNegative(["uptime", "up_time"]),
                       os: str(d, ["os", "platform", "system", "os_name"]),
                       message: str(d, ["message", "msg"]),
                       hostname: str(d, ["hostname", "host_name"]),
                       cpuModel: str(d, ["cpu_model", "cpuModel", "cpu_name", "processor"]),
                       cpuCores: nonNegative(["cpu_cores", "cpuCores", "cores", "cpu_count"]),
                       kernel: str(d, ["kernel", "kernel_version"]),
                       arch: str(d, ["arch", "architecture", "machine"]),
                       virtualization: str(d, ["virtualization", "virt", "hypervisor"]),
                       gpu: str(d, ["gpu", "gpu_model", "gpu_name"]),
                       memUsed: nonNegative(["mem_used", "memory_used", "memUsed", "ram_used"]),
                       memTotal: nonNegative(["mem_total", "memory_total", "memTotal", "ram_total"]),
                       diskUsed: nonNegative(["disk_used", "diskUsed"]),
                       diskTotal: nonNegative(["disk_total", "diskTotal"]),
                       swapUsed: nonNegative(["swap_used", "swapUsed"]),
                       swapTotal: nonNegative(["swap_total", "swapTotal"]),
                       connections: nonNegative(["connections", "tcp_connections", "conn_count"]),
                       cpuTemp: n(["cpu_temp", "cpuTemp"]).flatMap { (-50...200).contains($0) ? $0 : nil },
                       gpuPercent: percent(n(["gpu_percent", "gpuPercent"])),
                       dockerContainers: nonNegative(["docker_containers", "dockerContainers"]),
                       tailscale: parseTailscale(d["tailscale"]))
    }

    static func collect(_ o: Any, depth: Int = 0) -> [[String: Any]] {
        // 深度封顶：异常/恶意 Agent 返回深层嵌套 JSON 时递归不爆栈。
        guard depth < 8 else { return [] }
        if let d = o as? [String: Any] {
            for k in ["data", "servers", "nodes", "items", "result", "list"] {
                if let v = d[k] {
                    let r = collect(v, depth: depth + 1)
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
        if let a = o as? [Any] {
            // 封顶 512 条：4MB 响应能塞几万个小对象，全展开再逐个
            // 匹配主机名是纯浪费，正常面板列表远小于此。
            var out: [[String: Any]] = []
            for item in a {
                out.append(contentsOf: collect(item, depth: depth + 1))
                if out.count >= 512 { break }
            }
            return Array(out.prefix(512))
        }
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
        // 单字段封顶 512 字：异常 Agent 给 MB 级字符串不进界面/内存常驻。
        for k in keys {
            if let s = d[k] as? String { return String(s.prefix(512)) }
        }
        return ""
    }

    static func bool(_ d: [String: Any], _ keys: [String]) -> Bool {
        for k in keys {
            if let b = d[k] as? Bool { return b }
            if let v = d[k] as? NSNumber { return v.boolValue }
            if let s = d[k] as? String {
                if ["true", "1", "yes"].contains(s.lowercased()) { return true }
                if ["false", "0", "no"].contains(s.lowercased()) { return false }
            }
        }
        return false
    }

    // MARK: Tailscale（agent JSON 的 tailscale: {self: {...}, peers: [...]}）

    /// 解析 agent 上报的 tailscale 字段；没有或结构不对返回 nil，
    /// 页面据此走 Tailscale API 备选源 / 无数据引导，不编造设备。
    static func parseTailscale(_ raw: Any?) -> TailscaleStatus? {
        guard let d = raw as? [String: Any] else { return nil }
        var status = TailscaleStatus(source: "agent")
        if let selfDict = d["self"] as? [String: Any] {
            status.selfPeer = parseTailscalePeer(selfDict, isSelf: true)
        }
        if let peerList = d["peers"] as? [Any] {
            // 与 agent 侧同口径封顶 1000 台，列表渲染不无界。
            status.peers = peerList.prefix(1000).compactMap {
                ($0 as? [String: Any]).map { parseTailscalePeer($0, isSelf: false) }
            }
        }
        return status.isEmpty ? nil : status
    }

    static func parseTailscalePeer(_ d: [String: Any], isSelf: Bool) -> TailscalePeer {
        var peer = TailscalePeer()
        peer.hostname = str(d, ["hostname", "host_name", "name"])
        peer.dnsName = str(d, ["dns_name", "dnsName", "magic_dns", "fqdn"])
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if let list = d["ips"] as? [Any] ?? d["addresses"] as? [Any] {
            peer.ips = list.prefix(16).compactMap { $0 as? String }
                .filter { !$0.isEmpty }.map { String($0.prefix(64)) }
        } else {
            let single = str(d, ["ip", "ipv4", "tailscale_ip"])
            if !single.isEmpty { peer.ips = [single] }
        }
        peer.os = str(d, ["os", "platform"])
        peer.online = bool(d, ["online", "is_online"])
        peer.active = bool(d, ["active"])
        peer.relay = str(d, ["relay", "derp", "relay_region"])
        peer.curAddr = str(d, ["cur_addr", "curAddr", "current_addr", "endpoint"])
        peer.rxBytes = num(d, ["rx_bytes", "rxBytes", "rx"]).map { max($0, 0) }
        peer.txBytes = num(d, ["tx_bytes", "txBytes", "tx"]).map { max($0, 0) }
        peer.lastSeen = parseTailscaleDate(d["last_seen"] ?? d["lastSeen"])
        peer.latencyMs = num(d, ["latency_ms", "latencyMs", "latency"])
            .flatMap { $0.isFinite ? min(max($0, 0), 600_000) : nil }
        peer.exitNode = bool(d, ["exit_node", "exitNode", "exit_node_option"])
        peer.isSelf = isSelf
        // 本机只要上报了这份状态就是在线的，agent 没给 online 时不显示离线。
        if isSelf && d["online"] == nil && d["is_online"] == nil { peer.online = true }
        return peer
    }

    /// last_seen 可能是 ISO8601 字符串，也可能是 epoch 秒/毫秒数字。
    static func parseTailscaleDate(_ raw: Any?) -> Date? {
        if let v = (raw as? NSNumber)?.doubleValue, v > 0 {
            // 毫秒级 epoch 约 1.7e12，秒级约 1.7e9，按量级区分。
            return Date(timeIntervalSince1970: v > 1e11 ? v / 1000 : v)
        }
        guard let s = raw as? String, !s.isEmpty else { return nil }
        if let date = iso8601Fractional.date(from: s) { return date }
        if let date = iso8601.date(from: s) { return date }
        if let v = Double(s), v > 0 {
            return Date(timeIntervalSince1970: v > 1e11 ? v / 1000 : v)
        }
        return nil
    }

    private static let iso8601Fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

// MARK: - 配置导入 / 导出

/// 备份文件格式。不含 Token（只存钥匙串）；URL 里夹带的
/// 凭据参数导出时一并剥掉，见 redactedForBackup。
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
        return String(decoding: try encoder.encode(redactedForBackup), as: UTF8.self)
    }

    /// 导出副本：Token 本就不编码，但用户可能把凭据写进 URL
    /// （?token=… 或 user:pass@host），导出前剥掉，备份不带密钥。
    var redactedForBackup: ConfigBackup {
        var copy = self
        copy.sites = sites.map { site in
            var s = site
            s.baseURL = Self.stripURLCredentials(s.baseURL)
            s.token = ""
            return s
        }
        copy.servers = servers.map { server in
            var s = server
            s.url = Self.stripURLCredentials(s.url)
            s.token = ""
            return s
        }
        return copy
    }

    static func stripURLCredentials(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return text }
        let sensitive: Set<String> = ["token", "key", "api_key", "apikey",
                                      "password", "passwd", "secret", "auth",
                                      "access_token", "x-api-key", "x-key"]
        func isSensitive(_ rawName: String) -> Bool {
            // 参数名可能被百分号编码（%74oken），解码后再比对。
            let name = (rawName.removingPercentEncoding ?? rawName).lowercased()
            return sensitive.contains(name)
        }
        guard var components = URLComponents(string: trimmed),
              components.scheme != nil, components.host != nil else {
            // 无协议写法（192.168.1.10:9100/metrics?token=…）：
            // 手工剥 userinfo、敏感查询参数与整个 fragment。
            var result = trimmed
            if let hashIndex = result.firstIndex(of: "#") {
                result = String(result[..<hashIndex])
            }
            if let qIndex = result.firstIndex(of: "?") {
                let head = String(result[..<qIndex])
                let query = String(result[result.index(after: qIndex)...])
                let kept = query.split(separator: "&").filter {
                    !isSensitive(String($0.split(separator: "=").first ?? ""))
                }
                result = kept.isEmpty ? head : head + "?" + kept.joined(separator: "&")
            }
            if let atIndex = result.firstIndex(of: "@"),
               !result[..<atIndex].contains("/") {
                result = String(result[result.index(after: atIndex)...])
            }
            return result
        }
        components.user = nil
        components.password = nil
        // fragment 里也可能夹 token（#token=…），整段不带进备份/界面。
        components.fragment = nil
        if let items = components.queryItems {
            components.queryItems = items.filter { !isSensitive($0.name) }
            if components.queryItems?.isEmpty == true { components.queryItems = nil }
        }
        return components.string ?? text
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
    /// 只拼用户填的自己的 Agent / 探活地址，不自动补任何第三方接口；尾斜杠先去掉避免双斜杠。
    static func build(_ s: ServerNode) throws -> URL {
        try build(kind: s.kind, urlText: s.url, host: s.host)
    }

    /// 把主机字段规范成 URL 里能用的 authority：IPv6 裸地址加方括号，
    /// host:port 原样保留。含空格/斜杠/协议头的返回 nil。
    static func authority(_ raw: String) -> String? {
        let host = raw.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains(where: { $0.isWhitespace }),
              !host.contains("/"), !host.contains("://"),
              !host.contains("@"), !host.contains("?"), !host.contains("#"),
              host.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        if host.hasPrefix("[") {
            guard host.contains("]") else { return nil }
            return host
        }
        let colons = host.filter { $0 == ":" }.count
        if colons >= 2 { return "[\(host)]" }  // 裸 IPv6
        if colons == 1 {
            let parts = host.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty,
                  let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
        }
        return host
    }

    /// 主机字段去掉端口/方括号后的纯主机（TCP 探活、SSH 用）；
    /// 填了整条 URL 或带路径的返回 nil。
    static func hostOnly(_ raw: String) -> String? {
        let host = raw.trimmingCharacters(in: .whitespaces)
        guard let auth = authority(host) else { return nil }
        if auth.hasPrefix("[") {
            guard let end = auth.firstIndex(of: "]") else { return nil }
            return String(auth[auth.index(after: auth.startIndex)..<end])
        }
        if let colon = auth.firstIndex(of: ":") {
            return String(auth[..<colon])
        }
        return auth
    }

    static func build(kind: ProbeKind, urlText: String, host: String) throws -> URL {
        var text = urlText.trimmingCharacters(in: .whitespaces)
        let cleanHost = host.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            // 只填主机时：自建 Agent 按默认 9100/metrics 拼（自己的 agent 是明文 HTTP），
            // HTTP 探活按 https 首页拼。主机自带端口时不再补 9100。
            guard let auth = authority(cleanHost) else { throw URLError(.badURL) }
            if kind == .customJSON {
                let hasPort = auth.hasPrefix("[")
                    ? auth.contains("]:")
                    : auth.contains(":")
                text = hasPort ? "http://\(auth)/metrics" : "http://\(auth):9100/metrics"
            } else {
                text = "https://\(auth)"
            }
        }
        if !text.contains("://") {
            // 没写协议时自建 Agent 默认 http（agent 无 TLS，写 https 必失败），探活默认 https。
            // 形如 [::1]:9100/metrics 或 example.com/metrics 的主机段先规范化（IPv6 加括号）。
            let head = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
            if let auth = authority(head), auth != head {
                text = auth + String(text.dropFirst(head.count))
            }
            text = (kind == .customJSON ? "http://" : "https://") + text
        }
        // 去尾斜杠只在没有 query 时做，避免把 ?token=abc/ 的值截掉。
        if !text.contains("?") {
            while text.hasSuffix("/") { text.removeLast() }
        }
        guard let u = URL(string: text), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", u.host != nil else {
            throw URLError(.badURL)
        }
        return u
    }
}

// MARK: - 历史 CSV 导出

enum HistoryCSV {
    static let header = "timestamp_iso8601,server,cpu_percent,memory_percent,disk_percent,"
        + "net_in_bps,net_out_bps,traffic_in_bytes,traffic_out_bytes,latency_ms"

    static func escape(_ field: String) -> String {
        // 公式注入防护：服务器名以 = + - @ 开头时 Excel 会当公式执行。
        var value = field
        if let first = value.first, "=+-@\t\r".contains(first) {
            value = "'" + value
        }
        if value.contains(",") || value.contains("\"")
            || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private static func num(_ v: Double) -> String {
        guard v.isFinite else { return "0" }
        return v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(format: "%.3f", v)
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

// MARK: - 历史范围 / 聚合 / 账期（纯函数，可单测）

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
    /// 流量重置倒计时天数。重置日超过当月天数时按当月最后一天算
    /// （如每月 31 日重置，2 月在 28/29 日重置），不能算出不存在的日期。
    func daysToTrafficReset(now: Date = Date(), calendar: Calendar = .current) -> Int {
        let next = TrafficQuota.nextReset(resetDay: trafficResetDay, now: now, calendar: calendar)
        return max(calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: next)).day ?? 0, 0)
    }
}

// MARK: - 可用率（按天，纯函数可单测）

enum UptimeCalculator {
    /// 最近 days 天（旧→新）每天是否有在线采样。
    /// 历史只写在线点：首次采样之前的天返回 nil（无数据），之后没采样的天算离线 false，
    /// 不能只数有点的天，否则可用率永远是 100%。
    static func dailyOnline(points: [HistoryPoint], days: Int = 90,
                            now: Date = Date(), calendar: Calendar = .current) -> [Bool?] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        let sampledDays = Set(points.map { calendar.startOfDay(for: $0.date) })
        let firstDay = sampledDays.min()
        return (0..<days).map { offset in
            guard let day = calendar.date(byAdding: .day, value: offset - (days - 1), to: today) else { return nil }
            if sampledDays.contains(day) { return true }
            guard let firstDay, day >= firstDay else { return nil }
            return false
        }
    }

    /// 有数据天数里的在线占比；完全没数据返回 nil。
    static func rate(points: [HistoryPoint], days: Int = 90,
                     now: Date = Date(), calendar: Calendar = .current) -> Double? {
        let daily = dailyOnline(points: points, days: days, now: now, calendar: calendar).compactMap { $0 }
        guard !daily.isEmpty else { return nil }
        return Double(daily.filter { $0 }.count) / Double(daily.count)
    }
}

// MARK: - 流量账期（纯函数，可单测）

enum TrafficQuota {
    /// 某月重置日对应的日期（超过当月天数钳到月末），当天 00:00。
    static func resetDate(resetDay: Int, year: Int, month: Int,
                          calendar: Calendar = .current) -> Date {
        var comps = DateComponents(year: year, month: month, day: 1)
        let first = calendar.date(from: comps) ?? Date()
        let daysInMonth = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        comps.day = min(max(resetDay, 1), daysInMonth)
        return calendar.date(from: comps) ?? first
    }

    /// 当前账期开始时刻（最近一次重置日 00:00）。
    static func cycleStart(resetDay: Int, now: Date = Date(),
                           calendar: Calendar = .current) -> Date {
        let year = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: now)
        let thisMonth = resetDate(resetDay: resetDay, year: year, month: month, calendar: calendar)
        if now >= thisMonth { return thisMonth }
        let prev = calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? thisMonth
        return resetDate(resetDay: resetDay, year: calendar.component(.year, from: prev),
                         month: calendar.component(.month, from: prev), calendar: calendar)
    }

    static func nextReset(resetDay: Int, now: Date = Date(),
                          calendar: Calendar = .current) -> Date {
        let start = cycleStart(resetDay: resetDay, now: now, calendar: calendar)
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: start) ?? start
        let candidate = resetDate(resetDay: resetDay,
                                  year: calendar.component(.year, from: nextMonth),
                                  month: calendar.component(.month, from: nextMonth),
                                  calendar: calendar)
        return candidate > now ? candidate : nextMonth
    }

    /// 本账期已用流量（字节）。Agent 报的是开机累计量，必须减掉账期开始时的
    /// 基线（历史里账期开始前最后一个点）；没有基线返回 nil（数据不足，
    /// 调用方不要拿累计量冒充本期用量）。计数器因重启变小则按当前累计量算。
    static func cycleUsage(currentTotal: Double?, history: [HistoryPoint],
                           resetDay: Int, now: Date = Date(),
                           calendar: Calendar = .current) -> Double? {
        guard let currentTotal, currentTotal.isFinite else { return nil }
        let start = cycleStart(resetDay: resetDay, now: now, calendar: calendar)
        // 历史按时间有序（HistoryPolicy.prune 保证）：二分找账期开始前
        // 最后一个点，不再每轮渲染全扫至多 6000 点。
        var lo = 0, hi = history.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if history[mid].date <= start { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let baseline = history[lo - 1]
        let baseTotal = baseline.trafficIn + baseline.trafficOut
        if currentTotal < baseTotal { return currentTotal }
        return currentTotal - baseTotal
    }
}
