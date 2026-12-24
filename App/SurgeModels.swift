import Foundation

// Surge MCP 返回模型。真实字段名以服务端为准，这里全部宽容解码：
// 缺字段给默认值，常见别名（驼峰 / 连字符 / 下划线）都认，解不出也不崩。

/// Surge 出站模式（set_outbound_mode 的取值）。
enum SurgeOutboundMode: String, Codable, CaseIterable, Identifiable {
    case rule, global, direct
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rule: return "规则"
        case .global: return "全局"
        case .direct: return "直连"
        }
    }
}

/// get_status 返回。
struct SurgeStatus: Decodable, Equatable {
    var version: String?
    var profile: String?
    var mode: String?
    /// 运行秒数（服务端可能给数字也可能给字符串，统一转 Double）。
    var uptime: Double?
    var deviceName: String?
    var features: [String: Bool] = [:]

    var outboundMode: SurgeOutboundMode? {
        guard let mode else { return nil }
        return SurgeOutboundMode(rawValue: mode.lowercased())
    }

    /// 大白话运行时长，如「2 天 3 小时」。
    var uptimeText: String? {
        guard let uptime, uptime >= 0 else { return nil }
        let total = Int(uptime)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分钟" }
        if minutes > 0 { return "\(minutes) 分钟" }
        return "\(total) 秒"
    }

    private enum CodingKeys: String, CodingKey {
        case version, profile, mode, uptime, features
        case deviceName = "device-name"
        case deviceNameCamel = "deviceName"
        case deviceNameSnake = "device_name"
    }

    init(version: String? = nil, profile: String? = nil, mode: String? = nil,
         uptime: Double? = nil, deviceName: String? = nil, features: [String: Bool] = [:]) {
        self.version = version
        self.profile = profile
        self.mode = mode
        self.uptime = uptime
        self.deviceName = deviceName
        self.features = features
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        uptime = SurgeDecode.flexibleDouble(c, forKey: .uptime)
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName)
            ?? c.decodeIfPresent(String.self, forKey: .deviceNameCamel)
            ?? c.decodeIfPresent(String.self, forKey: .deviceNameSnake)
        features = SurgeDecode.flexibleBoolDict(c, forKey: .features)
    }
}

/// 策略组里的一个选项（节点或子组）。
struct SurgePolicyOption: Decodable, Equatable, Identifiable {
    var name: String
    var typeDescription: String?
    var enabled: Bool = true
    var isGroup: Bool = false
    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, enabled
        case typeDescription, type
        case typeDescriptionHyphen = "type-description"
        case description
        case isGroup
        case isGroupHyphen = "is-group"
        case isGroupSnake = "is_group"
    }

    init(name: String, typeDescription: String? = nil, enabled: Bool = true, isGroup: Bool = false) {
        self.name = name
        self.typeDescription = typeDescription
        self.enabled = enabled
        self.isGroup = isGroup
    }

    init(from decoder: Decoder) throws {
        // 选项也可能只是个字符串（纯节点名列表）。
        if let single = try? decoder.singleValueContainer(),
           let text = try? single.decode(String.self) {
            name = text
            typeDescription = nil
            enabled = true
            isGroup = false
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        typeDescription = try c.decodeIfPresent(String.self, forKey: .typeDescription)
            ?? c.decodeIfPresent(String.self, forKey: .typeDescriptionHyphen)
            ?? c.decodeIfPresent(String.self, forKey: .description)
            ?? c.decodeIfPresent(String.self, forKey: .type)
        enabled = SurgeDecode.flexibleBool(c, forKey: .enabled) ?? true
        isGroup = SurgeDecode.flexibleBool(c, forKey: .isGroup)
            ?? SurgeDecode.flexibleBool(c, forKey: .isGroupHyphen)
            ?? SurgeDecode.flexibleBool(c, forKey: .isGroupSnake)
            ?? false
    }
}

/// list_policy_groups 返回的一个策略组。
struct SurgePolicyGroup: Decodable, Equatable, Identifiable {
    var name: String
    var type: String?
    /// 当前选中的选项名。
    var selected: String?
    var options: [SurgePolicyOption] = []
    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, type, selected, options
        case current, selection, policies, choices
    }

    init(name: String, type: String? = nil, selected: String? = nil,
         options: [SurgePolicyOption] = []) {
        self.name = name
        self.type = type
        self.selected = selected
        self.options = options
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type)
        selected = try c.decodeIfPresent(String.self, forKey: .selected)
            ?? c.decodeIfPresent(String.self, forKey: .current)
            ?? c.decodeIfPresent(String.self, forKey: .selection)
        options = (try? c.decodeIfPresent([SurgePolicyOption].self, forKey: .options)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyOption].self, forKey: .policies)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyOption].self, forKey: .choices)) ?? nil
            ?? []
    }
}

/// list_requests 返回的一条请求记录。
struct SurgeRequest: Decodable, Identifiable {
    /// 本地生成的标识，只供 SwiftUI 列表用，不来自服务端。
    var id = UUID()
    var remoteHost: String = ""
    var policyName: String?
    var rule: String?
    var method: String?
    var failed: Bool = false
    var inBytes: Int64 = 0
    var outBytes: Int64 = 0

    private enum CodingKeys: String, CodingKey {
        case remoteHost, policyName, rule, method, failed, inBytes, outBytes
        case remoteHostHyphen = "remote-host"
        case host, url
        case policyNameHyphen = "policy-name"
        case policy
        case inBytesHyphen = "in-bytes"
        case outBytesHyphen = "out-bytes"
        case downloadBytes, uploadBytes
    }

    init(remoteHost: String = "", policyName: String? = nil, rule: String? = nil,
         method: String? = nil, failed: Bool = false, inBytes: Int64 = 0, outBytes: Int64 = 0) {
        self.remoteHost = remoteHost
        self.policyName = policyName
        self.rule = rule
        self.method = method
        self.failed = failed
        self.inBytes = inBytes
        self.outBytes = outBytes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        remoteHost = try c.decodeIfPresent(String.self, forKey: .remoteHost)
            ?? c.decodeIfPresent(String.self, forKey: .remoteHostHyphen)
            ?? c.decodeIfPresent(String.self, forKey: .host)
            ?? c.decodeIfPresent(String.self, forKey: .url)
            ?? ""
        policyName = try c.decodeIfPresent(String.self, forKey: .policyName)
            ?? c.decodeIfPresent(String.self, forKey: .policyNameHyphen)
            ?? c.decodeIfPresent(String.self, forKey: .policy)
        rule = try c.decodeIfPresent(String.self, forKey: .rule)
        method = try c.decodeIfPresent(String.self, forKey: .method)
        failed = SurgeDecode.flexibleBool(c, forKey: .failed) ?? false
        inBytes = SurgeDecode.flexibleInt64(c, forKey: .inBytes)
            ?? SurgeDecode.flexibleInt64(c, forKey: .inBytesHyphen)
            ?? SurgeDecode.flexibleInt64(c, forKey: .downloadBytes)
            ?? 0
        outBytes = SurgeDecode.flexibleInt64(c, forKey: .outBytes)
            ?? SurgeDecode.flexibleInt64(c, forKey: .outBytesHyphen)
            ?? SurgeDecode.flexibleInt64(c, forKey: .uploadBytes)
            ?? 0
    }
}

/// test_policies 返回的单个节点测速结果。
struct SurgePolicyTestResult: Decodable, Equatable, Identifiable {
    var name: String
    /// 延迟毫秒；测不通为 nil。
    var latencyMs: Double?
    var success: Bool?
    var message: String?
    var id: String { name }

    /// 是否测通：优先看 success，没给就看有没有延迟。
    var isReachable: Bool { success ?? (latencyMs != nil) }

    private enum CodingKeys: String, CodingKey {
        case name, policy, success, ok, message, error
        case latencyMs, latency, delay, ms, rtt
    }

    init(name: String, latencyMs: Double? = nil, success: Bool? = nil, message: String? = nil) {
        self.name = name
        self.latencyMs = latencyMs
        self.success = success
        self.message = message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
            ?? c.decodeIfPresent(String.self, forKey: .policy)
            ?? ""
        latencyMs = SurgeDecode.flexibleDouble(c, forKey: .latencyMs)
            ?? SurgeDecode.flexibleDouble(c, forKey: .latency)
            ?? SurgeDecode.flexibleDouble(c, forKey: .delay)
            ?? SurgeDecode.flexibleDouble(c, forKey: .ms)
            ?? SurgeDecode.flexibleDouble(c, forKey: .rtt)
        success = SurgeDecode.flexibleBool(c, forKey: .success)
            ?? SurgeDecode.flexibleBool(c, forKey: .ok)
        message = try c.decodeIfPresent(String.self, forKey: .message)
            ?? c.decodeIfPresent(String.self, forKey: .error)
    }
}

// MARK: - 列表外壳（服务端可能直接给数组，也可能包一层对象）

struct SurgePolicyGroupList: Decodable {
    var groups: [SurgePolicyGroup] = []

    private enum CodingKeys: String, CodingKey {
        case groups, policyGroups, policies, items, data
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let array = try? single.decode([SurgePolicyGroup].self) {
            groups = array
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = (try? c.decodeIfPresent([SurgePolicyGroup].self, forKey: .groups)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyGroup].self, forKey: .policyGroups)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyGroup].self, forKey: .policies)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyGroup].self, forKey: .items)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyGroup].self, forKey: .data)) ?? nil
            ?? []
    }
}

struct SurgeRequestList: Decodable {
    var requests: [SurgeRequest] = []

    private enum CodingKeys: String, CodingKey {
        case requests, items, data, records
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let array = try? single.decode([SurgeRequest].self) {
            requests = array
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requests = (try? c.decodeIfPresent([SurgeRequest].self, forKey: .requests)) ?? nil
            ?? (try? c.decodeIfPresent([SurgeRequest].self, forKey: .items)) ?? nil
            ?? (try? c.decodeIfPresent([SurgeRequest].self, forKey: .records)) ?? nil
            ?? (try? c.decodeIfPresent([SurgeRequest].self, forKey: .data)) ?? nil
            ?? []
    }
}

struct SurgePolicyTestResultList: Decodable {
    var results: [SurgePolicyTestResult] = []

    private enum CodingKeys: String, CodingKey {
        case results, policies, items, data
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let array = try? single.decode([SurgePolicyTestResult].self) {
            results = array
            return
        }
        // 也可能是 { "节点名": 延迟毫秒 } 这样的字典。
        if let single = try? decoder.singleValueContainer(),
           let dict = try? single.decode([String: Double].self), !dict.isEmpty {
            results = dict.map { SurgePolicyTestResult(name: $0.key, latencyMs: $0.value, success: true) }
                .sorted { $0.name < $1.name }
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = (try? c.decodeIfPresent([SurgePolicyTestResult].self, forKey: .results)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyTestResult].self, forKey: .policies)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyTestResult].self, forKey: .items)) ?? nil
            ?? (try? c.decodeIfPresent([SurgePolicyTestResult].self, forKey: .data)) ?? nil
            ?? []
    }
}

// MARK: - 宽容解码小工具

enum SurgeDecode {
    static func flexibleBool<K: CodingKey>(_ c: KeyedDecodingContainer<K>, forKey key: K) -> Bool? {
        if let v = try? c.decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        if let v = try? c.decodeIfPresent(String.self, forKey: key) {
            switch v.lowercased() {
            case "true", "yes", "1", "enabled", "on": return true
            case "false", "no", "0", "disabled", "off": return false
            default: return nil
            }
        }
        return nil
    }

    static func flexibleDouble<K: CodingKey>(_ c: KeyedDecodingContainer<K>, forKey key: K) -> Double? {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(String.self, forKey: key) { return Double(v) }
        return nil
    }

    static func flexibleInt64<K: CodingKey>(_ c: KeyedDecodingContainer<K>, forKey key: K) -> Int64? {
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return Int64(v) }
        if let v = try? c.decodeIfPresent(String.self, forKey: key) { return Int64(v) }
        return nil
    }

    /// features 这类 [String: Bool]，值也可能是字符串 / 数字，逐个宽容转。
    static func flexibleBoolDict<K: CodingKey>(_ c: KeyedDecodingContainer<K>, forKey key: K) -> [String: Bool] {
        if let v = try? c.decodeIfPresent([String: Bool].self, forKey: key) { return v }
        if let v = try? c.decodeIfPresent([String: String].self, forKey: key) {
            return v.mapValues { ["true", "yes", "1", "enabled", "on"].contains($0.lowercased()) }
        }
        if let v = try? c.decodeIfPresent([String: Int].self, forKey: key) {
            return v.mapValues { $0 != 0 }
        }
        return [:]
    }
}
