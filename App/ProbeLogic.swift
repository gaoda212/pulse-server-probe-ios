import Foundation

/// JSON 解析前预扫描：深度/结构 token 封顶在解析器之前。
/// 解析后封顶挡不住深层嵌套让解析器栈溢出（try? 抓不住崩溃）。
enum JSONGuard {
    static func isSafe(_ data: Data, maxDepth: Int = 64,
                       maxTokens: Int = 200_000) -> Bool {
        var depth = 0, tokens = 0
        var inString = false, escaped = false
        for byte in data {
            if inString {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { inString = false }
                continue
            }
            switch byte {
            case 0x22: inString = true; tokens += 1
            case 0x7B, 0x5B:
                depth += 1; tokens += 1
                if depth > maxDepth { return false }
            case 0x7D, 0x5D:
                depth -= 1; tokens += 1
                if depth < 0 { return false }
            case 0x2C, 0x3A: tokens += 1
            default: break
            }
            if tokens > maxTokens { return false }
        }
        return depth == 0 && !inString
    }
}

// MARK: - 格式化（纯函数，可单测）

/// 服务端数值转 Int 显示：NaN/无穷/超大值直接 Int() 会运行时
/// 陷阱崩溃（延迟、连接数等都来自网络数据），统一钳到安全范围。
func safeInt(_ v: Double) -> Int {
    guard v.isFinite else { return 0 }
    return Int(min(max(v, -9.0e15), 9.0e15).rounded())
}

func pct(_ v: Double?) -> String {
    // 异常值（NaN/超大）不能让 Int 转换崩掉界面。
    guard let v, v.isFinite else { return "—" }
    return "\(Int(min(max(v, 0), 100).rounded()))%"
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
        return issues
    }
}

// MARK: - 历史数据保留策略

enum HistoryPolicy {
    static let maxAgeDays = 30.0
    static let maxPoints = 6000
    /// 全局点数上限：单台 6000 点 × 台数无界时整份历史
    /// 常驻内存 + 每轮编码落盘都失控；超了从最长的序列
    /// 头部逐批裁最旧的点。
    static let maxTotalPoints = 20000

    static func pruneGlobal(_ history: [UUID: [HistoryPoint]]) -> [UUID: [HistoryPoint]] {
        var out = history
        var total = out.values.reduce(0) { $0 + $1.count }
        while total > maxTotalPoints {
            guard let longest = out.max(by: { $0.value.count < $1.value.count }),
                  !longest.value.isEmpty else { break }
            let drop = min(longest.value.count, max(1, total - maxTotalPoints))
            out[longest.key] = Array(longest.value.dropFirst(drop))
            total -= drop
        }
        return out.filter { !$0.value.isEmpty }
    }

    /// 按时间排序，丢掉超过保留期的点，再截到上限。离线零点由调用方不写入。
    static func prune(_ points: [HistoryPoint], now: Date = Date()) -> [HistoryPoint] {
        let cutoff = now.addingTimeInterval(-maxAgeDays * 86400)
        // 清洗 + 丢未来点 + 同时间戳去重（保留最后一点）：
        // 0.12.49 下午历史从上午 0 点涨到 12-13 点后约 3 秒
        // 闪退，重复/未来时间戳进 Charts 是嫌疑之一，先隔离。
        var byDate: [Date: HistoryPoint] = [:]
        byDate.reserveCapacity(min(points.count, maxPoints))
        for point in points where point.date >= cutoff {
            if let clean = point.sanitized(now: now) {
                byDate[clean.date] = clean
            }
        }
        var kept = byDate.values.sorted { $0.date < $1.date }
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
            case .appTransportSecurityRequiresSecureConnection:
                return "明文地址已被系统拦截，请改 https 或私网地址"
            case .badServerResponse: return "服务器响应异常"
            default: break
            }
        }
        // 系统错误文案可能拼入完整 URL（含夹带凭据）：剥干净封顶再显示。
        let text = URLCredentials.stripURLCredentials(error.localizedDescription)
        return text.isEmpty ? "请求失败" : String(text.prefix(300))
    }
}

// MARK: - 指标解析（只解析自己的 Agent JSON，字段宽松）

enum MetricsParser {
    static func parse(data: Data, kind: ProbeKind, host: String) -> Metrics {
        guard JSONGuard.isSafe(data),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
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
        func nonNegative(_ keys: [String]) -> Double? { n(keys).map { min(max($0, 0), 9.0e15) } }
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
            let values = arr.compactMap { ($0 as? NSNumber)?.doubleValue }.filter(\.isFinite)
            if values.count > 0 { load1 = values[0] }
            if values.count > 1 { load5 = values[1] }
            if values.count > 2 { load15 = values[2] }
        }
        if load1 == nil { load1 = n(["load"]) }
        load1 = load1.map { min(max($0, 0), 1_000_000) }; load5 = load5.map { min(max($0, 0), 1_000_000) }; load15 = load15.map { min(max($0, 0), 1_000_000) }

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
    /// 页面据此走默认 Agent 源 / 无数据引导，不编造设备。
    static func parseTailscale(_ raw: Any?) -> TailscaleStatus? {
        guard let d = raw as? [String: Any] else { return nil }
        var status = TailscaleStatus()
        if let selfDict = d["self"] as? [String: Any] {
            status.selfPeer = parseTailscalePeer(selfDict, isSelf: true)
        }
        if let peerList = d["peers"] as? [Any] {
            // 与 agent 侧同口径封顶 1000 台，列表渲染不无界。
            // 按 id 去重且剔除与 self 重复的一台：新 Agent 若把
            // 本机同时放进 peers，ForEach 重复 id 会让列表串行/崩。
            var seen = Set<String>()
            if let selfPeer = status.selfPeer { seen.insert(selfPeer.id) }
            status.peers = peerList.prefix(1000).compactMap {
                ($0 as? [String: Any]).map { parseTailscalePeer($0, isSelf: false) }
            }.filter { seen.insert($0.id).inserted }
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
        peer.rxBytes = num(d, ["rx_bytes", "rxBytes", "rx"]).flatMap { $0.isFinite ? min(max($0, 0), 9.0e15) : nil }
        peer.txBytes = num(d, ["tx_bytes", "txBytes", "tx"]).flatMap { $0.isFinite ? min(max($0, 0), 9.0e15) : nil }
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
        func sane(_ date: Date) -> Date? {
            // 2000–2100 之外视为异常数据，不生成天文 Date。
            (946_684_800...4_102_444_800).contains(date.timeIntervalSince1970)
                ? date : nil
        }
        if let v = (raw as? NSNumber)?.doubleValue, v.isFinite, v > 0 {
            return sane(Date(timeIntervalSince1970: v > 1e11 ? v / 1000 : v))
        }
        guard let s = raw as? String, !s.isEmpty else { return nil }
        if let date = iso8601Fractional.date(from: s) { return sane(date) }
        if let date = iso8601.date(from: s) { return sane(date) }
        if let v = Double(s), v.isFinite, v > 0 {
            return sane(Date(timeIntervalSince1970: v > 1e11 ? v / 1000 : v))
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

// MARK: - URL 凭据剥离

/// 显示 URL 前剥掉夹带的凭据（?token=… / user:pass@host / fragment），
/// 界面与日志里不回显密钥。原配置备份导入/导出已随设置页精简删除，
/// 只保留这个仍在用的剥离函数。
enum URLCredentials {
    /// 从 URL 里抽出夹带的凭据（?token= 等敏感参数、userinfo 密码），
    /// 返回剥干净的 URL 与抽出的凭据。保存/迁移时凭据进钥匙串，
    /// URL 本身不再明文落 UserDefaults。
    static func extract(from text: String) -> (cleaned: String, token: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var token: String?
        if let components = URLComponents(string: trimmed) {
            if let password = components.password, !password.isEmpty {
                token = password
            }
            if token == nil, let items = components.queryItems {
                let sensitive: Set<String> = ["token", "key", "api_key", "apikey",
                                              "password", "passwd", "secret", "auth",
                                              "access_token", "x-api-key", "x-key"]
                token = items.first {
                    sensitive.contains($0.name.lowercased())
                        && !($0.value ?? "").isEmpty
                }?.value
            }
        } else if let qIndex = trimmed.firstIndex(of: "?") {
            let query = String(trimmed[trimmed.index(after: qIndex)...])
                .split(separator: "#").first.map(String.init) ?? ""
            for pair in query.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let name = (String(parts[0]).removingPercentEncoding
                            ?? String(parts[0])).lowercased()
                if ["token", "key", "api_key", "apikey", "password",
                    "passwd", "secret", "auth", "access_token"].contains(name) {
                    token = String(parts[1]).removingPercentEncoding
                        ?? String(parts[1])
                    break
                }
            }
        }
        return (stripURLCredentials(text), token)
    }

    static func stripURLCredentials(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return text }
        let sensitive: Set<String> = ["token", "key", "api_key", "apikey",
                                      "password", "passwd", "secret", "auth",
                                      "access_token", "x-api-key", "x-key"]
        func isSensitive(_ rawName: String) -> Bool {
            // 参数名可能被百分号/双重编码，解两遍再子串比对：
            // auth_token/client_secret/token[] 都要剥。
            var name = rawName.lowercased()
            for _ in 0..<2 {
                name = name.removingPercentEncoding ?? name
            }
            return sensitive.contains { name.contains($0) }
                || name.contains("auth") || name.contains("session")
                || name.contains("signature") || name.contains("credential")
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
        // 重构失败 fail-closed：宁可返回空，不回退含凭据原文。
        return components.string ?? ""
    }
}

// MARK: - 明文凭据拦截

/// 公网 http 不发送任何凭据（Token/Key）：明文过公网等于公开。
/// https 任意主机、http 私网/环回/link-local/CGNAT(tailnet)/
/// .local/.ts.net 才允许带凭据。
enum CredentialSafety {
    static func allowsCredential(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" { return true }
        guard scheme == "http", let host = url.host else { return false }
        return isPrivateHost(host)
    }

    /// 局域网明文 http：私网但非 tailnet（100.64/10 经 WireGuard
    /// 加密）、非环回。Token 在同网段明文可被嗅探，编辑页要提示；
    /// 自建 Agent 私网免 Token，默认不填就没有这个问题。
    static func isPlaintextLAN(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased() else { return false }
        if host == "localhost" || host == "::1" { return false }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) {
            return false  // tailnet，WireGuard 加密
        }
        if parts.count == 4, parts[0] == 127 { return false }
        return isPrivateHost(host)
    }

    static func isPrivateHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // 只认 mDNS .local：.lan/.home/.internal 非保留后缀、
        // .ts.net 的 Funnel 名公网可解析，http 都不能发凭据
        // （tailnet 名走 https，默认 endpoint 本就是 https）。
        if host == "localhost" || host.hasSuffix(".local") {
            return true
        }
        if host.contains(":") {
            // IPv6：环回 / link-local fe80::/10 / unique-local fc00::/7。
            // 先验字符集，fdzz:: 这类非法地址不算私网。
            guard host.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." })
            else { return false }
            return host == "::1" || host.hasPrefix("fe8") || host.hasPrefix("fe9")
                || host.hasPrefix("fea") || host.hasPrefix("feb")
                || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        // 必须恰好四段纯数字：192.168.1.1.evil.com 用 compactMap
        // 会凑出四段被误判私网，凭据就发去公网域名了。
        let rawParts = host.split(separator: ".", omittingEmptySubsequences: false)
        // 前导零按八进制解析的系统语义与 Int() 十进制不一致：
        // 010.0.0.1 会被判私网 10.x、实际连 8.0.0.1 公网。
        // 只接受无前导零四段十进制（单段 0 除外）。
        guard rawParts.allSatisfy({
            $0 == "0" || (!$0.hasPrefix("0") && $0.allSatisfy(\.isNumber))
        }) else { return false }
        let parts = rawParts.compactMap { Int($0) }
        guard rawParts.count == 4, parts.count == 4,
              parts.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true  // CGNAT，含 tailnet 100.64/10
        default: return false
        }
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
        // URL 夹带的凭据一律剥掉再请求：凭据只走钥匙串 + 请求头，
        // 不进 URL（会进日志/历史/重定向）。
        let cleaned = URLCredentials.stripURLCredentials(u.absoluteString)
        guard let cleanedURL = URL(string: cleaned) else {
            throw URLError(.badURL)
        }
        return cleanedURL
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
        guard p.isFinite else { return nil }
        let v = values.filter(\.isFinite).sorted()
        guard !v.isEmpty else { return nil }
        let idx = min(v.count - 1, max(0, Int((p * Double(v.count)).rounded(.up)) - 1))
        return v[idx]
    }
    /// 把点聚合到最多 maxBuckets 个桶；average/p95 按桶，ewma 逐点平滑后抽稀。
    static func aggregate(_ points: [HistoryPoint], mode: ChartAggregation,
                          maxBuckets: Int = 120) -> [HistoryPoint] {
        let maxBuckets = max(maxBuckets, 2)
        // 图表数据清洗：有限值钳制 + 同时间戳去重 + 排序，
        // 坏点不进 Charts 的 monotone 插值。
        var byDate: [Date: HistoryPoint] = [:]
        for point in points {
            if let clean = point.sanitized() { byDate[clean.date] = clean }
        }
        let pts = byDate.values.sorted { $0.date < $1.date }
        if mode == .ewma {
            var out: [HistoryPoint] = []
            var cpu: Double?, mem: Double?, netIn: Double?, netOut: Double?, lat: Double?
            func smooth(_ old: Double?, _ v: Double) -> Double { old.map { $0 * 0.75 + v * 0.25 } ?? v }
            for p in pts {
                cpu = smooth(cpu, p.cpu); mem = smooth(mem, p.memory)
                netIn = smooth(netIn, p.netIn); netOut = smooth(netOut, p.netOut); lat = smooth(lat, p.latencyMs)
                out.append(HistoryPoint(cpu: cpu!, memory: mem!, netIn: netIn!, netOut: netOut!,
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
                                    disk: pick(\.disk), latencyMs: pick(\.latencyMs),
                                    load1: pick(\.load1), swap: pick(\.swap), date: last.date))
        }
        return out
    }
    static func downsample(_ pts: [HistoryPoint], maxBuckets: Int) -> [HistoryPoint] {
        guard pts.count > maxBuckets, maxBuckets > 1 else { return pts }
        let step = Double(pts.count - 1) / Double(maxBuckets - 1)
        return (0..<maxBuckets).map {
            pts[min(pts.count - 1, max(0, Int((Double($0) * step).rounded())))]
        }
    }
    static func summary(_ values: [Double]) -> (min: Double, avg: Double, p95: Double, max: Double)? {
        let values = values.filter(\.isFinite).map { min(max($0, -9.0e15), 9.0e15) }
        guard !values.isEmpty else { return nil }
        return (values.min()!, values.reduce(0, +) / Double(values.count),
                percentile(values, 0.95) ?? 0, values.max()!)
    }
}
