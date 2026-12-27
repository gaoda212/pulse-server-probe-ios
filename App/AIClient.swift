import Foundation

// MARK: - AI 管理入口：配置 / 动作模型 / 指令解析
//
// Ziggy 本体在 Muse 里，没法嵌进 App。这里接用户自己的 AI 服务接口
// （OpenAI 兼容 chat completions）：AI 只负责把自然语言听懂成结构化
// 动作，真正执行前在本机让用户确认（确认流程在 AIControlView）。
// 没填 Key 时走本地关键词规则，基础指令照样能用。
// Key 只存 Keychain（KeychainHelper，key = "aiAPIKey"），不落
// UserDefaults、不回显、不写死在代码里。

/// AI 接口配置：地址 + 模型存 UserDefaults，Key 存 Keychain。
struct AIConfig: Codable, Equatable {
    var endpoint: String = AIConfig.defaultEndpoint
    var model: String = AIConfig.defaultModel

    static let defaultEndpoint = "https://api.openai.com/v1/chat/completions"
    static let defaultModel = "gpt-4o-mini"
    /// AI Key 在 Keychain 里的 key 名（service = com.example.pulse）。
    static let apiKeyKeychainKey = "aiAPIKey"
    private static let defaultsKey = "aiConfig"

    init(endpoint: String = AIConfig.defaultEndpoint,
         model: String = AIConfig.defaultModel) {
        self.endpoint = endpoint
        self.model = model
    }

    private enum CodingKeys: String, CodingKey { case endpoint, model }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint)
            ?? AIConfig.defaultEndpoint
        model = try c.decodeIfPresent(String.self, forKey: .model)
            ?? AIConfig.defaultModel
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(endpoint, forKey: .endpoint)
        try c.encode(model, forKey: .model)
    }

    /// 去空白、空值回退默认，实际请求用这个。
    var normalizedEndpoint: String {
        let text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? AIConfig.defaultEndpoint : text
    }
    var normalizedModel: String {
        let text = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? AIConfig.defaultModel : text
    }

    static func load() -> AIConfig {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let config = try? JSONDecoder().decode(AIConfig.self, from: data)
        else { return AIConfig() }
        return config
    }

    /// 保存地址 + 模型（规范化后落盘，空值存默认值）。
    func save() {
        let normalized = AIConfig(endpoint: normalizedEndpoint, model: normalizedModel)
        if let data = try? JSONEncoder().encode(normalized) {
            UserDefaults.standard.set(data, forKey: AIConfig.defaultsKey)
        }
    }

    // MARK: Key（只存 Keychain）

    /// 已保存的 Key；没存或为空返回 nil。只在发请求时读，不回显到界面。
    static var storedAPIKey: String? {
        guard let key = KeychainHelper.load(key: apiKeyKeychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return key
    }

    /// 只查钥匙串里有没有，不把 Key 本身读进内存（界面出现/发送前
    /// 都会查，没必要每次都复制一份密钥出来）。
    static var hasAPIKey: Bool { KeychainHelper.hasValue(key: apiKeyKeychainKey) }

    /// 保存 Key；传空字符串等同删除。
    static func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainHelper.delete(key: apiKeyKeychainKey)
        } else {
            KeychainHelper.save(trimmed, key: apiKeyKeychainKey)
        }
    }

    static func clearAPIKey() {
        KeychainHelper.delete(key: apiKeyKeychainKey)
    }
}

// MARK: - 结构化动作

/// AI / 本地规则把一句话解析成的动作。执行在 AIControlView，
/// 写操作必须经用户确认卡确认后才执行。
/// 重启 / 停止 Surge 这类危险动作本轮不支持：解析层直接给出
/// unknown 拒绝说明，永远不会变成可执行动作。
enum AIAction: Codable, Equatable {
    /// 查看 Surge + 设备状态（只读，直接执行）。
    case queryStatus
    /// 把策略组切到某个节点；group 为空 = 没说清哪个组，
    /// 由界面按节点名在当前策略组里定位，定位不了就请用户补充。
    case switchPolicy(group: String, policy: String)
    /// 切出站模式，mode 取值 rule / global / direct。
    case setMode(mode: String)
    /// 节点测速；names 为空 = 全部节点。
    case testPolicies(names: [String])
    /// 清 Surge 的 DNS 缓存。
    case flushDNS
    /// 刷新全部设备状态（只读，直接执行）。
    case refreshDevices
    /// 没听懂 / 不支持（含危险动作拒绝），text 是给用户看的大白话。
    case unknown(text: String)

    /// 大白话描述，确认卡和结果回显都用这个。
    var summary: String {
        switch self {
        case .queryStatus:
            return "查看 Surge 和设备当前状态"
        case .switchPolicy(let group, let policy):
            if group.isEmpty { return "切换到节点「\(policy)」" }
            return "把策略组「\(group)」切到「\(policy)」"
        case .setMode(let mode):
            return "把 Surge 出站模式切到\(AIAction.modeTitle(mode))模式"
        case .testPolicies(let names):
            if names.isEmpty { return "给全部节点测速" }
            let shown = names.prefix(8).joined(separator: "、")
            let more = names.count > 8 ? " 等共 \(names.count) 个" : ""
            return "给 \(names.count) 个节点测速：\(shown)\(more)"
        case .flushDNS:
            return "清除 Surge 的 DNS 缓存"
        case .refreshDevices:
            return "刷新全部设备状态"
        case .unknown(let text):
            return text.isEmpty ? "没听懂这句指令" : text
        }
    }

    /// rule / global / direct → 规则 / 全局 / 直连。
    static func modeTitle(_ mode: String) -> String {
        switch mode.lowercased() {
        case "rule": return "规则"
        case "global": return "全局"
        case "direct": return "直连"
        default: return mode
        }
    }

    /// 把 AI / 用户给的模式说法规范化成 rule / global / direct，
    /// 认不出来返回 nil。
    static func normalizedMode(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch text {
        case "rule", "规则", "规则模式": return "rule"
        case "global", "全局", "全局模式": return "global"
        case "direct", "直连", "直连模式": return "direct"
        default: return nil
        }
    }
}

// MARK: - 解析错误（大白话）

enum AIClientError: LocalizedError {
    case notConfigured
    case invalidEndpoint(String)
    case http(status: Int, message: String?)
    case badResponse(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没配置 AI 接口，这句本地规则也听不懂。"
                + "点右上角齿轮填 API 地址、Key 和模型，或者先用基础指令："
                + "查状态、全部测速、清 DNS 缓存、切规则模式、切到某个节点。"
        case .invalidEndpoint:
            // 不回显地址原文：地址里可能夹带凭据参数。
            return "AI 接口地址不对。请在设置里检查，"
                + "要填完整的 chat completions 地址（公网须 https）。"
        case .http(let status, let message):
            if let message, !message.isEmpty {
                return "AI 接口返回错误（HTTP \(status)）：\(message)"
            }
            return "AI 接口返回错误（HTTP \(status)），请检查 Key、模型名和地址。"
        case .badResponse(let detail):
            return "AI 返回的内容看不懂：\(detail)。可以再说一遍，或换个说法。"
        case .network(let detail):
            return "连不上 AI 接口：\(detail)。检查网络和接口地址后重试，"
                + "基础指令（查状态、测速等）不填 Key 也能用。"
        }
    }
}

// MARK: - 指令解析客户端

struct AIClient {
    var config: AIConfig

    init(config: AIConfig = .load()) {
        self.config = config
    }

    /// 把一句话解析成动作。
    /// - 危险动作（重启 / 停止 Surge）本地直接拒绝，不发给 AI。
    /// - 没配置 Key：走本地关键词规则，听不懂抛 notConfigured 大白话错误。
    /// - 配置了 Key：POST OpenAI 兼容接口，system prompt 带可用动作和
    ///   当前策略组 / 设备上下文，要求只返回 JSON {action, params}；
    ///   接口失败时本地规则能听懂的先兜底执行，听不懂才抛接口错误。
    /// - context 由调用方拼（策略组、当前选中、设备在线情况），
    ///   不要把任何 Token / Key / 主机地址放进 context。
    func parse(command: String, context: String) async throws -> AIAction {
        // 指令长度上限：粘贴进来的超长文本不该原样进解析和请求体。
        let text = String(command.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(2000))
        guard !text.isEmpty else {
            return .unknown(text: "先说一句指令吧，比如「查状态」或「切到某个节点」。")
        }
        if AIClient.isDangerousCommand(text) {
            return .unknown(text: AIClient.dangerousRefusal)
        }
        guard let apiKey = AIConfig.storedAPIKey else {
            if let local = AIClient.localParse(command: text) { return local }
            throw AIClientError.notConfigured
        }
        do {
            return try await parseRemote(command: text, context: context, apiKey: apiKey)
        } catch {
            // 接口挂了但本地规则能听懂：先把事办了，不让用户干等。
            if let local = AIClient.localParse(command: text) { return local }
            throw error
        }
    }

    // MARK: 远程解析（OpenAI 兼容 chat completions）

    private func parseRemote(command: String, context: String,
                             apiKey: String) async throws -> AIAction {
        let endpoint = config.normalizedEndpoint
        guard let url = URL(string: endpoint),
              AIClient.isEndpointAllowed(url) else {
            throw AIClientError.invalidEndpoint(endpoint)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": config.normalizedModel,
            "temperature": 0,
            "messages": [
                ["role": "system", "content": AIClient.systemPrompt(context: context)],
                ["role": "user", "content": command],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            // 解析结果只需要一小段 JSON，2MB 上限挡住异常大响应。
            (data, response) = try await BoundedHTTP.shared.fetch(
                request, limit: 2 * 1024 * 1024)
        } catch {
            throw AIClientError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let decoded = try? JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        guard (200..<300).contains(status) else {
            throw AIClientError.http(status: status,
                                     message: decoded?.error?.message)
        }
        guard let content = decoded?.choices?.first?.message?.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIClientError.badResponse("接口没有返回内容")
        }
        return AIClient.action(fromJSONText: content)
    }

    /// Key 以 Bearer 头发送：公网地址必须 https，明文 http 只允许
    /// 本机/局域网/tailnet（自建兼容接口），防 Key 在公网明文外发。
    static func isEndpointAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if scheme == "https" { return true }
        guard scheme == "http" else { return false }
        if host == "localhost" || host.hasSuffix(".local")
            || host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 10 || parts[0] == 127 { return true }
            if parts[0] == 192 && parts[1] == 168 { return true }
            if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
            if parts[0] == 100 && (64...127).contains(parts[1]) { return true }
        }
        // IPv6 私网/链路本地：必须含冒号才是地址字面量，
        // 否则 fd.evil.com 这类公网域名会被 hasPrefix 误放行明文 http。
        guard host.contains(":") else { return false }
        return host == "::1" || host.hasPrefix("fd") || host.hasPrefix("fc")
            || host.hasPrefix("fe8") || host.hasPrefix("fe9")
            || host.hasPrefix("fea") || host.hasPrefix("feb")
    }

    private static func systemPrompt(context: String) -> String {
        """
        你是 Nexus 家庭网络中控的指令解析器。用户用自然语言下指令，\
        你只负责把指令翻译成一个结构化动作，不直接执行任何操作。

        可用动作（action 取值只能是下面这些）：
        - queryStatus：查看 Surge 和设备状态。params 为 {}
        - switchPolicy：把某个策略组切到某个节点。params 为 {"group":"策略组名","policy":"节点名"}
        - setMode：切 Surge 出站模式。params 为 {"mode":"rule|global|direct"}（规则=rule，全局=global，直连=direct）
        - testPolicies：节点测速。params 为 {"names":["节点名",...]}，names 为空数组表示全部节点
        - flushDNS：清 Surge 的 DNS 缓存。params 为 {}
        - refreshDevices：刷新全部设备状态。params 为 {}
        - unknown：听不懂、缺关键信息或不支持时用。params 为 {"text":"用大白话说明原因或请用户补充什么"}

        规则：
        1. 只返回一个 JSON 对象，格式 {"action":"...","params":{...}}，不要解释、不要 markdown 代码围栏。
        2. group 和 policy 必须原样抄下面上下文里出现的名字，不要编造不存在的策略组或节点；用户没说清哪个组时 group 给空字符串。
        3. 重启、停止、关闭 Surge 这类危险动作不支持，返回 unknown 并在 text 里说明。
        4. 和管设备、管 Surge 无关的闲聊返回 unknown，text 里简单说明你只能帮忙管设备和 Surge。

        当前上下文：
        \(context.isEmpty ? "（暂无上下文）" : String(context.prefix(12000)))
        """
    }

    /// 宽容解析 AI 返回的 JSON：剥 markdown 代码围栏、容忍前后废话、
    /// params 缺失或字段直接放在顶层、动作名别名、names 给字符串等。
    /// 解析不出来一律 unknown，不抛错、不猜动作。
    static func action(fromJSONText text: String) -> AIAction {
        guard let object = extractJSONObject(from: text),
              let rawAction = (object["action"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawAction.isEmpty else {
            return .unknown(text: "AI 返回的格式看不懂，换个说法再试一次。")
        }
        // params 和顶层字段合并，params 优先。
        var fields = object
        if let params = object["params"] as? [String: Any] {
            for (key, value) in params { fields[key] = value }
        }
        func stringField(_ keys: [String]) -> String {
            for key in keys {
                if let value = fields[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            return ""
        }

        switch rawAction {
        case "queryStatus", "query_status", "status":
            return .queryStatus
        case "switchPolicy", "switch_policy", "selectPolicy", "select_policy":
            let policy = stringField(["policy", "name", "node", "target"])
            guard !policy.isEmpty else {
                return .unknown(text: "AI 没说清要切到哪个节点，请把节点名说全再试一次。")
            }
            return .switchPolicy(group: stringField(["group", "policyGroup"]),
                                 policy: policy)
        case "setMode", "set_mode", "mode", "outboundMode":
            let rawMode = stringField(["mode", "value"])
            guard let mode = AIAction.normalizedMode(rawMode) else {
                return .unknown(text: "要切的模式没听清，只有规则、全局、直连三种。")
            }
            return .setMode(mode: mode)
        case "testPolicies", "test_policies", "test", "speedTest":
            return .testPolicies(names: namesField(fields["names"] ?? fields["name"]))
        case "flushDNS", "flush_dns", "flushDns", "dns":
            return .flushDNS
        case "refreshDevices", "refresh_devices", "refresh":
            return .refreshDevices
        case "unknown":
            let reason = stringField(["text", "reason", "message"])
            return .unknown(text: reason.isEmpty
                ? "这句没听懂，换个说法试试，比如「查状态」「全部测速」。"
                : reason)
        default:
            // 重启 / 停止 Surge 等危险动作，AI 返回也拒绝。
            if isDangerousActionName(rawAction) {
                return .unknown(text: dangerousRefusal)
            }
            return .unknown(text: "AI 给的动作「\(rawAction)」不在支持范围里，没有执行。")
        }
    }

    /// names 可能是数组，也可能是逗号分隔的字符串。
    private static func namesField(_ value: Any?) -> [String] {
        // 上限 512：AI 返回再多也只取前 512 个，免得测速名单无界膨胀。
        if let array = value as? [String] {
            return array.prefix(512)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if let text = value as? String {
            return text
                .components(separatedBy: CharacterSet(charactersIn: ",，、;；"))
                .prefix(512)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    /// 从 AI 文本里抠出第一个 JSON 对象：先剥代码围栏，
    /// 再取第一个 { 到最后一个 } 之间的内容。
    private static func extractJSONObject(from text: String) -> [String: Any]? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            var lines = cleaned.components(separatedBy: .newlines)
            lines.removeFirst()
            if lines.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true {
                lines.removeLast()
            }
            cleaned = lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}"), start <= end else { return nil }
        let jsonText = String(cleaned[start...end])
        guard let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return nil }
        return dict
    }

    // MARK: 本地规则兜底（没填 Key 也能用基础指令）

    static let dangerousRefusal =
        "重启 / 停止 Surge 这类危险动作我不支持，也不会执行。"
        + "需要的话请在 Surge 里手动操作。"

    /// 指令里带重启 / 停止 Surge 之类危险意图。
    static func isDangerousCommand(_ command: String) -> Bool {
        let compact = command.lowercased().filter { !$0.isWhitespace }
        let restartWords = ["重启", "重新启动", "restart", "reboot"]
        if restartWords.contains(where: { compact.contains($0) }) { return true }
        let stopWords = ["停止", "停掉", "关闭", "关掉", "stop", "shutdown", "kill"]
        let targets = ["surge", "代理", "vpn", "服务"]
        return stopWords.contains(where: { compact.contains($0) })
            && targets.contains(where: { compact.contains($0) })
    }

    private static func isDangerousActionName(_ action: String) -> Bool {
        let lower = action.lowercased()
        let words = ["restart", "reboot", "stop", "shutdown", "kill", "poweroff"]
        return words.contains(where: { lower.contains($0) })
    }

    /// 关键词匹配基础指令；听不懂返回 nil（由调用方提示配置 AI 接口）。
    /// 传了当前策略组时，「切到 X」「测速 X」能按真实节点名精确匹配；
    /// 没传时靠句式提取，group 可能为空，界面再按节点名定位。
    static func localParse(command: String,
                           groups: [SurgePolicyGroup] = []) -> AIAction? {
        let raw = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if isDangerousCommand(raw) { return .unknown(text: dangerousRefusal) }
        let compact = raw.lowercased().filter { !$0.isWhitespace }

        // 清 DNS 缓存（要在「刷新」之前判断，免得「刷新 DNS」被当成刷新设备）。
        if compact.contains("dns"),
           compact.contains("清") || compact.contains("flush")
            || compact.contains("刷新") || compact.contains("缓存") {
            return .flushDNS
        }
        if compact.contains("清缓存") { return .flushDNS }

        // 出站模式（要在「切到 X」之前判断，免得「切到规则模式」被当成切节点）。
        if let mode = localMode(compact) { return .setMode(mode: mode) }

        // 测速。
        if compact.contains("测速") || compact.contains("测试延迟")
            || compact.contains("测延迟") || compact.contains("speedtest") {
            let matched = matchedOptionNames(in: raw, groups: groups)
            if !matched.isEmpty { return .testPolicies(names: matched) }
            return .testPolicies(names: extractedTestNames(from: raw, compact: compact))
        }

        // 切节点：先按真实策略组 / 节点名匹配，再按句式提取。
        if compact.contains("切") || compact.contains("换") || compact.contains("用")
            || compact.contains("switch") {
            if let action = matchedSwitch(in: raw, groups: groups) { return action }
            if let action = extractedSwitch(from: raw) { return action }
        }

        // 查状态（「刷新状态」也归这里，执行时会先刷新再汇报）。
        if compact.contains("状态") || compact.contains("怎么样")
            || compact.contains("在线吗") || compact.contains("status")
            || compact.contains("查一下") || compact.contains("健康") {
            return .queryStatus
        }

        // 刷新设备。
        if compact.contains("刷新") || compact.contains("更新一下")
            || compact.contains("refresh") {
            return .refreshDevices
        }
        return nil
    }

    private static func localMode(_ compact: String) -> String? {
        // 关闭全局 / 直连 = 回到规则模式。
        if compact.contains("关闭全局") || compact.contains("退出全局")
            || compact.contains("关闭直连") || compact.contains("退出直连") {
            return "rule"
        }
        let modeWords: [(String, String)] = [
            ("规则", "rule"), ("全局", "global"), ("直连", "direct"),
        ]
        for (word, mode) in modeWords {
            guard compact.contains(word) else { continue }
            if compact.contains("\(word)模式") || compact.contains("切\(word)")
                || compact.contains("换\(word)") || compact.contains("改\(word)")
                || compact.contains("切到\(word)") {
                return mode
            }
        }
        if compact.contains("rulemode") { return "rule" }
        if compact.contains("globalmode") { return "global" }
        if compact.contains("directmode") { return "direct" }
        return nil
    }

    /// 指令里直接出现了哪些真实节点名（测速指定节点用）。
    private static func matchedOptionNames(in raw: String,
                                           groups: [SurgePolicyGroup]) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for group in groups {
            for option in group.options where option.name.count >= 2 {
                if seen.insert(option.name).inserted, raw.contains(option.name) {
                    names.append(option.name)
                    if names.count >= 512 { return names }
                }
            }
        }
        return names
    }

    /// 按真实策略组 / 节点名匹配「切到 X」。
    private static func matchedSwitch(in raw: String,
                                      groups: [SurgePolicyGroup]) -> AIAction? {
        // 组名和节点名都出现：最确定。
        for group in groups where raw.contains(group.name) {
            for option in group.options where raw.contains(option.name) {
                return .switchPolicy(group: group.name, policy: option.name)
            }
        }
        // 只出现节点名：唯一命中直接定组；多组都有同名节点则 group 留空，
        // 界面会请用户补充是哪个组。
        var hits: [(group: String, policy: String)] = []
        outer: for group in groups {
            for option in group.options
            where option.name.count >= 2 && raw.contains(option.name) {
                hits.append((group.name, option.name))
                // 只需要区分 0 / 1 / 多个，命中第二个就可以停，
                // 不必把全部策略组扫完。
                if hits.count > 1 { break outer }
            }
        }
        if hits.count == 1 {
            return .switchPolicy(group: hits[0].group, policy: hits[0].policy)
        }
        if hits.count > 1 {
            return .switchPolicy(group: "", policy: hits[0].policy)
        }
        return nil
    }

    /// 按句式提取「把 X 切到 Y」「切到 Y」「换成 Y」「switch to Y」。
    private static func extractedSwitch(from raw: String) -> AIAction? {
        let patterns = ["切换到", "切到", "换成", "换到", "改成", "改为", "使用", "用"]
        for pattern in patterns {
            guard let range = raw.range(of: pattern) else { continue }
            let policy = cleanPolicyName(String(raw[range.upperBound...]))
            guard !policy.isEmpty else { continue }
            // 「用户状态怎么样」「用什么节点好」是问句，不是切节点指令。
            let questionWords = ["什么", "怎么样", "状态", "吗", "？", "?", "多少", "为什么"]
            if questionWords.contains(where: { policy.contains($0) }) { return nil }
            let prefix = String(raw[..<range.lowerBound])
            return .switchPolicy(group: cleanGroupName(prefix), policy: policy)
        }
        if let range = raw.range(of: "switch to ", options: .caseInsensitive) {
            let policy = cleanPolicyName(String(raw[range.upperBound...]))
            if !policy.isEmpty {
                return .switchPolicy(group: "", policy: policy)
            }
        }
        return nil
    }

    private static func cleanPolicyName(_ text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix("的") || name.hasPrefix("：") || name.hasPrefix(":") {
            name = String(name.dropFirst())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let suffixes = ["节点", "看看", "一下", "吧", "。", "！", "？", ".", "!", "?"]
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where name.hasSuffix(suffix) && name.count > suffix.count {
                name = String(name.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        return name
    }

    /// 从「把 X」「帮我把 X」之类前缀里提取策略组名，提取不到返回空。
    private static func cleanGroupName(_ prefix: String) -> String {
        var text = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        for filler in ["请", "帮我", "麻烦", "把", "将"] {
            text = text.replacingOccurrences(of: filler, with: "")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["策略组", "组", "的"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 前缀太长多半不是组名（是整句话），宁可留空让界面定位。
        if text.count > 20 { return "" }
        return text
    }

    /// 「测速 US01、JP01」提取指定节点；「全部测速」返回空 = 全部。
    /// 提取结果会先上确认卡给用户看，提错了可以取消，不会直接执行。
    private static func extractedTestNames(from raw: String, compact: String) -> [String] {
        if compact.contains("全部") || compact.contains("所有") { return [] }
        var text = raw
        for filler in ["帮我", "请", "给", "测速", "测试", "延迟", "一下",
                       "看看", "快不快", "怎么样", "多少", "的", "吧", "节点"] {
            text = text.replacingOccurrences(of: filler, with: " ")
        }
        return text
            .components(separatedBy: CharacterSet(charactersIn: " ,，、;；/"))
            .prefix(512)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - OpenAI 兼容响应（宽容解码）

private struct ChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            var content: String?

            private enum CodingKeys: String, CodingKey { case content }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if let text = try? c.decodeIfPresent(String.self, forKey: .content) {
                    content = text
                } else if let parts = try? c.decodeIfPresent([ContentPart].self,
                                                              forKey: .content) {
                    // 部分兼容接口把 content 给成分段数组。
                    content = parts.compactMap(\.text).joined()
                } else {
                    content = nil
                }
            }

            struct ContentPart: Decodable {
                var text: String?
            }
        }
        var message: Message?
    }
    struct APIError: Decodable {
        var message: String?
    }
    var choices: [Choice]?
    var error: APIError?
}
