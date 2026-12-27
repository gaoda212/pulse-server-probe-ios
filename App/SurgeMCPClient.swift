import Foundation
import Combine

// Surge MCP 客户端：Apple TV 上的 Surge 经 Tailscale 暴露的 MCP 服务。
// 协议：JSON-RPC 2.0，方法 tools/call，params = {name, arguments}，
// 结果在 result.content[0].text 里，是一段 JSON 字符串；header X-Key 认证。
// Key 只存钥匙串（KeychainHelper，key = "surgeMCPKey"），不写死、不落明文。
// 危险工具 restart_engine / stop_surge 本轮不暴露任何入口。

/// Surge MCP 连接配置（不含 Key，Key 在钥匙串）。
struct SurgeMCPConfig: Codable, Equatable {
    static let defaultEndpoint = HomeNetwork.surgeMCPEndpoint
    /// Key 在钥匙串里的 key 名。
    static let keychainKey = "surgeMCPKey"
    private static let defaultsKey = "surgeMCPConfig"

    var endpoint: String = SurgeMCPConfig.defaultEndpoint

    init(endpoint: String = SurgeMCPConfig.defaultEndpoint) {
        self.endpoint = endpoint
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let saved = try c.decodeIfPresent(String.self, forKey: .endpoint)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        endpoint = saved.isEmpty ? SurgeMCPConfig.defaultEndpoint : saved
    }

    private enum CodingKeys: String, CodingKey { case endpoint }

    static func load() -> SurgeMCPConfig {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let config = try? JSONDecoder().decode(SurgeMCPConfig.self, from: data) {
            return config
        }
        return SurgeMCPConfig()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: SurgeMCPConfig.defaultsKey)
        }
    }
}

/// Surge MCP 错误，文案都是大白话，可直接显示给用户。
enum SurgeMCPError: LocalizedError {
    case notConfigured
    case badEndpoint
    case unauthorized
    case httpStatus(Int)
    case rpcError(String)
    case toolError(String)
    case badResponse(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没填 Surge MCP 的 Key，去设置里填一下就能连 Apple TV 上的 Surge。"
        case .badEndpoint:
            return "Surge MCP 地址格式不对，检查一下设置里的地址。"
        case .unauthorized:
            return "Key 不对或没权限（401），检查设置里填的 Surge MCP Key。"
        case .httpStatus(let code):
            return "Surge MCP 服务返回 HTTP \(code)，稍后再试或检查 Apple TV 上的 Surge 是否在运行。"
        case .rpcError(let message):
            return "Surge 返回错误：\(message)"
        case .toolError(let message):
            return "Surge 执行失败：\(message)"
        case .badResponse(let message):
            return "Surge 返回的数据看不懂：\(message)"
        case .transport(let message):
            return "连不上 Surge MCP：\(message)。确认手机在 Tailscale 里、Apple TV 开着。"
        }
    }
}

/// 低层客户端：发一次 tools/call，拿回内层 JSON 数据。无状态，可随用随建。
struct SurgeMCPClient {
    var config: SurgeMCPConfig
    var key: String
    var timeout: TimeInterval = 15

    /// 调用一个 MCP 工具，返回 result.content[0].text 解析出的 JSON 数据。
    /// text 不是 JSON 时，把原文包成 JSON 字符串数据返回，调用方按需处理。
    func call(tool: String, arguments: [String: Any] = [:]) async throws -> Data {
        guard !key.isEmpty else { throw SurgeMCPError.notConfigured }
        guard let url = URL(string: config.endpoint),
              let scheme = url.scheme, scheme == "https" || scheme == "http" else {
            throw SurgeMCPError.badEndpoint
        }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": ["name": tool, "arguments": arguments],
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(key, forHTTPHeaderField: "X-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            // 上限 32MB：list_requests / 配置文本可以不小，但不能无界；
            // 超了及时断开，不让异常响应把内存吃满。
            (data, response) = try await BoundedHTTP.shared.fetch(
                request, limit: 32 * 1024 * 1024)
        } catch {
            throw SurgeMCPError.transport(FriendlyError.message(for: error))
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw SurgeMCPError.unauthorized }
        guard (200..<300).contains(code) else { throw SurgeMCPError.httpStatus(code) }
        return try SurgeMCPClient.extractToolJSON(from: data)
    }

    /// 调用工具并把内层 JSON 解码成模型。
    func call<T: Decodable>(_ type: T.Type, tool: String,
                            arguments: [String: Any] = [:]) async throws -> T {
        let data = try await call(tool: tool, arguments: arguments)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            // 不把响应原文拼进错误文案：配置类响应可能含凭据，
            // 错误文案会进界面、也可能被 AI 页回显。
            throw SurgeMCPError.badResponse(data.isEmpty ? "空响应" : "字段对不上")
        }
    }

    // MARK: - JSON-RPC 信封解析

    private struct RPCEnvelope: Decodable {
        struct RPCError: Decodable {
            var code: Int?
            var message: String?
        }
        struct ResultBody: Decodable {
            struct ContentItem: Decodable {
                var type: String?
                var text: String?
            }
            var content: [ContentItem]?
            var isError: Bool?
        }
        var result: ResultBody?
        var error: RPCError?
    }

    static func extractToolJSON(from data: Data) throws -> Data {
        let envelopeData = unwrapEventStream(data)
        let envelope: RPCEnvelope
        do {
            envelope = try JSONDecoder().decode(RPCEnvelope.self, from: envelopeData)
        } catch {
            throw SurgeMCPError.badResponse(envelopeData.isEmpty ? "空响应" : "不是 JSON-RPC 信封")
        }
        if let rpcError = envelope.error {
            throw SurgeMCPError.rpcError(rpcError.message ?? "未知错误（code \(rpcError.code ?? 0)）")
        }
        guard let result = envelope.result else {
            throw SurgeMCPError.badResponse("响应里没有 result")
        }
        let text = result.content?.first(where: { $0.text != nil })?.text ?? ""
        if result.isError == true {
            throw SurgeMCPError.toolError(text.isEmpty ? "工具执行出错" : text)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return Data("{}".utf8) }
        // text 以 JSON 起始字符开头就原样返回（调用方还会再解码一遍，
        // 这里不再整段 JSONSerialization 校验，避免大响应解析两次）；
        // 纯文本包成 JSON 字符串。
        if let first = trimmed.first, "{[\"".contains(first) {
            return Data(trimmed.utf8)
        }
        return (try? JSONEncoder().encode(trimmed)) ?? Data("{}".utf8)
    }

    /// MCP 的 streamable HTTP 有时会用 SSE（event:/data: 行）返回，抽出 data 行拼回 JSON。
    private static func unwrapEventStream(_ data: Data) -> Data {
        // 先看首字节：普通 JSON 响应不必整段转 String 再 trim 复制两遍。
        let head = data.prefix(64)
        let headText = String(decoding: head, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard headText.hasPrefix("event:") || headText.hasPrefix("data:") else { return data }
        let text = String(decoding: data, as: UTF8.self)
        let payloads = text.split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { line -> String? in
                let line = line.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("data:") else { return nil }
                return String(line.dropFirst("data:".count))
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty && $0 != "[DONE]" }
        // 取最后一条带 result/error 的消息；没有就取最后一条。
        let chosen = payloads.last(where: { $0.contains("\"result\"") || $0.contains("\"error\"") })
            ?? payloads.last
        return chosen?.data(using: .utf8) ?? data
    }
}

/// Surge 状态 Store，供 UI 观察。所有方法失败都只写 lastError，不崩、不抛给 UI。
@MainActor final class SurgeMCPStore: ObservableObject {
    @Published var status: SurgeStatus?
    @Published var groups: [SurgePolicyGroup] = []
    @Published var requests: [SurgeRequest] = []
    /// 最近一次测速结果，按节点名索引。
    @Published var testResults: [String: SurgePolicyTestResult] = [:]
    @Published var lastError: String?
    @Published var isLoading = false
    /// 最近一次成功刷新时刻：刷新失败时界面据此标注旧状态。
    @Published var lastUpdatedAt: Date?
    /// 是否已填 Key（没填时 UI 应引导去设置）。
    @Published var isConfigured = false
    @Published var config: SurgeMCPConfig {
        didSet { config.save() }
    }

    /// 正在跑的 refresh：并发调用合并成一次，不重复发请求、
    /// 不让慢的旧响应覆盖新状态。
    private var refreshTask: Task<Void, Never>?
    /// loadRequests 代次：只应用最后一次调用的结果。
    private var requestsGeneration = 0
    /// 请求记录最多留 500 条、测速结果最多留 2000 个节点，
    /// 服务端返回再多也不无界占内存（界面也只展示最近的）。
    private static let maxRequests = 500
    private static let maxTestResults = 2000

    init() {
        config = SurgeMCPConfig.load()
        isConfigured = KeychainHelper.hasValue(key: SurgeMCPConfig.keychainKey)
        if !isConfigured {
            lastError = SurgeMCPError.notConfigured.errorDescription
        }
    }

    // MARK: - 设置（供设置页调用）

    /// 保存 / 清除 Key（空字符串 = 清除）。保存后自动刷新一次。
    func setKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        KeychainHelper.save(trimmed, key: SurgeMCPConfig.keychainKey)
        isConfigured = !trimmed.isEmpty
        if isConfigured {
            Task { await refresh() }
        } else {
            status = nil
            groups = []
            requests = []
            lastError = SurgeMCPError.notConfigured.errorDescription
        }
    }

    /// 改 endpoint（空字符串恢复默认）。
    func setEndpoint(_ endpoint: String) {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        config.endpoint = trimmed.isEmpty ? SurgeMCPConfig.defaultEndpoint : trimmed
    }

    // MARK: - 读取

    /// 拉状态 + 策略组。已有一轮在跑时直接等它，不重复发请求
    /// （下拉刷新、AI 页、写后自动刷新经常撞在一起）。
    func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { @MainActor in await self.performRefresh() }
        refreshTask = task
        await task.value
        if refreshTask == task { refreshTask = nil }
    }

    private func performRefresh() async {
        guard let client = makeClient() else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            // 状态与策略组并行拉，不串行等两轮往返。
            async let fetchedStatus = client.call(SurgeStatus.self, tool: "get_status")
            async let fetchedGroups = client.call(SurgePolicyGroupList.self,
                                                  tool: "list_policy_groups")
            // 两份都拿到才一起发布：一份成功一份失败时不把新状态
            // 配旧策略组展示（模式/选中会互相矛盾）。
            let newStatus = try await fetchedStatus
            let newGroups = try await fetchedGroups.groups
            status = newStatus
            groups = Self.sanitizedGroups(newGroups)
            lastError = nil
            lastUpdatedAt = Date()
        } catch {
            if !Task.isCancelled { lastError = SurgeMCPStore.friendly(error) }
        }
    }

    /// 策略组封顶 + 按名去重：异常响应给几万组/同名组会让列表
    /// 渲染爆炸、SwiftUI id 重复串行；正常配置远小于上限。
    static func sanitizedGroups(_ groups: [SurgePolicyGroup]) -> [SurgePolicyGroup] {
        var seenGroups = Set<String>()
        var out: [SurgePolicyGroup] = []
        for var group in groups.prefix(200) {
            guard seenGroups.insert(group.name).inserted else { continue }
            var seenOptions = Set<String>()
            group.options = Array(group.options.prefix(2000).filter {
                seenOptions.insert($0.name).inserted
            })
            out.append(group)
        }
        return out
    }

    /// 拉最近请求记录。failedOnly 时只留失败的（服务端参数 + 本地再过滤一遍）。
    func loadRequests(failedOnly: Bool = false) async {
        guard let client = makeClient() else { return }
        requestsGeneration += 1
        let generation = requestsGeneration
        isLoading = true
        defer { if generation == requestsGeneration { isLoading = false } }
        do {
            let arguments: [String: Any] = failedOnly ? ["failed_only": true] : [:]
            var list = try await client.call(SurgeRequestList.self, tool: "list_requests",
                                             arguments: arguments).requests
            if failedOnly { list = list.filter(\.failed) }
            // 期间又发起过更新的加载：旧结果丢弃，不覆盖新筛选。
            guard generation == requestsGeneration else { return }
            requests = Array(list.prefix(Self.maxRequests))
            lastError = nil
        } catch {
            guard generation == requestsGeneration else { return }
            lastError = SurgeMCPStore.friendly(error)
        }
    }

    /// 给一批节点测速，结果进 testResults 并返回。失败返回空数组、错误进 lastError。
    @discardableResult
    func testPolicies(names: [String]) async -> [SurgePolicyTestResult] {
        // 去重 + 封顶 512，与 AI 解析层同口径，名单不无界膨胀。
        var seen = Set<String>()
        let names = names.filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(512).map { $0 }
        guard !names.isEmpty, let client = makeClient() else { return [] }
        isLoading = true
        defer { isLoading = false }
        do {
            let results = try await client.call(SurgePolicyTestResultList.self,
                                                tool: "test_policies",
                                                arguments: ["policies": names]).results
            for result in results where !result.name.isEmpty {
                testResults[result.name] = result
            }
            // 节点改名/换订阅后旧名字会一直留在字典里，封顶：
            // 超了只保留本轮结果，旧的整批丢掉。
            if testResults.count > Self.maxTestResults {
                testResults = Dictionary(
                    results.filter { !$0.name.isEmpty }.map { ($0.name, $0) },
                    uniquingKeysWith: { _, last in last })
            }
            lastError = nil
            return results
        } catch {
            // 用户取消测速不是故障，不弹错误横幅。
            if !Task.isCancelled { lastError = SurgeMCPStore.friendly(error) }
            return []
        }
    }

    // MARK: - 写入（成功后自动 refresh；返回是否成功）

    /// 在策略组里选一个节点/子组。
    @discardableResult
    func selectPolicy(group: String, policy: String) async -> Bool {
        await performWrite(tool: "select_group_policy",
                           arguments: ["group": group, "policy": policy])
    }

    /// 切出站模式：规则 / 全局 / 直连。
    @discardableResult
    func setMode(_ mode: SurgeOutboundMode) async -> Bool {
        // 服务端枚举是 rule/proxy/direct，全局模式传 proxy（不是 global）。
        let wire = mode == .global ? "proxy" : mode.rawValue
        return await performWrite(tool: "set_outbound_mode", arguments: ["mode": wire])
    }

    /// 切出站模式（字符串版，取值 rule / global / direct，大小写不敏感）。
    @discardableResult
    func setMode(_ rawMode: String) async -> Bool {
        guard let mode = SurgeOutboundMode(rawValue: rawMode.lowercased()) else {
            lastError = "模式不对，只能是 rule（规则）、global（全局）或 direct（直连）。"
            return false
        }
        return await setMode(mode)
    }

    /// 清 DNS 缓存。
    @discardableResult
    func flushDNS() async -> Bool {
        await performWrite(tool: "flush_dns_cache", arguments: [:])
    }

    // MARK: - MCP 命令页通用执行

    /// 执行任意 MCP 命令（MCP 服务器页点选），返回打码后的可读结果。
    /// 写操作与其它写共用串行闸；成功后刷新状态，界面不留旧值。
    func executeTool(name: String, arguments: [String: Any],
                     isWrite: Bool) async throws -> String {
        guard let client = makeClient() else {
            throw SurgeMCPError.notConfigured
        }
        if isWrite {
            guard !isWriting else {
                throw SurgeMCPError.toolError("上一个写操作还在执行，等它完成再试。")
            }
            isWriting = true
        }
        defer { if isWrite { isWriting = false } }
        let data = try await client.call(tool: name, arguments: arguments)
        lastError = nil
        if isWrite {
            // 同 performWrite：写前启动的 refresh 拿的是旧状态，
            // 等它结束再真刷一次；不能丢个 Task 就释放写闸，
            // 否则下一个写会和这轮刷新交叉、界面停在旧值。
            if let inFlight = refreshTask {
                await inFlight.value
                if refreshTask == inFlight { refreshTask = nil }
            }
            await refresh()
        }
        return SurgeMCPStore.renderResult(data)
    }

    /// 结果渲染：JSON 美化 + 敏感字段打码 + 长度封顶，配置全文也不原样外露凭据。
    static func renderResult(_ data: Data) -> String {
        let cap = 60000
        var text: String
        if let object = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(
               withJSONObject: redact(object),
               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            text = String(decoding: pretty, as: UTF8.self)
        } else {
            text = String(decoding: data, as: UTF8.self)
        }
        text = redactText(text)
        if text.count > cap {
            text = String(text.prefix(cap)) + "\n…（结果太长，只显示前 \(cap) 字）"
        }
        return text.isEmpty ? "（无返回内容，执行成功）" : text
    }

    private static let sensitiveKeys = ["password", "passwd", "psk", "secret",
                                        "token", "apikey", "api_key",
                                        "private", "credential",
                                        "authorization", "cookie"]
    private static func isSensitive(_ key: String) -> Bool {
        let lower = key.lowercased()
        return sensitiveKeys.contains { lower.contains($0) }
            || lower == "key" || lower.hasSuffix("-key") || lower.hasSuffix("_key")
    }
    private static func redact(_ value: Any, depth: Int = 0) -> Any {
        // 深度封顶：32MB 响应能塞深层嵌套，递归不封顶会爆栈。
        guard depth < 32 else { return "•••" }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict {
                out[key] = isSensitive(key) ? "•••" : redact(item, depth: depth + 1)
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map { redact($0, depth: depth + 1) }
        }
        if let string = value as? String { return redactText(string) }
        return value
    }

    /// 配置文本打码：password= / psk= / token= 等整行值遮掉，
    /// 以及 URL 里的 user:pass@。只遮值，保留结构方便看。
    private static func redactText(_ text: String) -> String {
        var out = text
        let patterns = [
            // key=value / "key": "带空格的值" 都遮：引号值整段遮，
            // 裸值遮到分隔符为止。
            "(?i)(bearer\\s+)[A-Za-z0-9._~+/=-]+",
            "(?i)(password|passwd|psk|secret|token|api[-_]?key|private[-_]?key|x[-_]?key|authorization|cookie)(\\s*[:=]\\s*)(\"[^\"]*\"|'[^']*'|[^\\s,;]+)",
            "(://)[^/@\\s:]+:[^/@\\s]+@",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            let template = pattern.hasPrefix("(://)") ? "$1•••@"
                : pattern.hasPrefix("(?i)(bearer") ? "$1•••" : "$1$2•••"
            out = regex.stringByReplacingMatches(
                in: out, range: range, withTemplate: template)
        }
        return out
    }

    // MARK: - 内部

    /// 写操作串行化：连点两次切换不并发发两个写请求互相覆盖。
    private var isWriting = false

    private func performWrite(tool: String, arguments: [String: Any]) async -> Bool {
        guard !isWriting, let client = makeClient() else { return false }
        isWriting = true
        defer { isWriting = false }
        isLoading = true
        do {
            _ = try await client.call(tool: tool, arguments: arguments)
        } catch {
            isLoading = false
            lastError = SurgeMCPStore.friendly(error)
            return false
        }
        isLoading = false
        lastError = nil
        // 写之前启动的那轮 refresh 拿到的是旧状态，不能合并：
        // 等它结束后再真正刷一次，界面才是写完之后的状态。
        if let inFlight = refreshTask {
            await inFlight.value
            if refreshTask == inFlight { refreshTask = nil }
        }
        await refresh()
        return true
    }

    /// 没填 Key 时置 isConfigured=false 并给大白话提示，返回 nil。
    private func makeClient() -> SurgeMCPClient? {
        guard let key = KeychainHelper.load(key: SurgeMCPConfig.keychainKey),
              !key.isEmpty else {
            isConfigured = false
            lastError = SurgeMCPError.notConfigured.errorDescription
            return nil
        }
        isConfigured = true
        return SurgeMCPClient(config: config, key: key)
    }

    private static func friendly(_ error: Error) -> String {
        if let surgeError = error as? SurgeMCPError {
            return surgeError.errorDescription ?? "Surge MCP 出错了"
        }
        return FriendlyError.message(for: error)
    }
}
