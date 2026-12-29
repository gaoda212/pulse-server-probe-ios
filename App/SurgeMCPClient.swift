import Foundation
import Combine

// Surge MCP 客户端：Apple TV 上的 Surge 经 Tailscale 暴露的 MCP 服务。
// 协议：JSON-RPC 2.0，方法 tools/call，params = {name, arguments}，
// 结果在 result.content[0].text 里，是一段 JSON 字符串；header X-Key 认证。
// Key 只存钥匙串（KeychainHelper，key = "surgeMCPKey"），不写死、不落明文。
// 危险工具 restart_engine / stop_surge 在 MCP 页有入口，红色确认后才执行。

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
        // endpoint 夹带的凭据抽进钥匙串（已有 Key 不覆盖），
        // 地址本身剥干净，不明文落 UserDefaults。
        let extracted = URLCredentials.extract(from: saved)
        if let token = extracted.token, !token.isEmpty,
           !KeychainHelper.hasValue(key: SurgeMCPConfig.keychainKey) {
            KeychainHelper.save(token, key: SurgeMCPConfig.keychainKey)
        }
        endpoint = extracted.cleaned.isEmpty
            ? SurgeMCPConfig.defaultEndpoint : extracted.cleaned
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
        var clean = self
        clean.endpoint = URLCredentials.stripURLCredentials(endpoint)
        if let data = try? JSONEncoder().encode(clean) {
            UserDefaults.standard.set(data, forKey: SurgeMCPConfig.defaultsKey)
        }
    }
}

/// Surge MCP 错误，文案都是大白话，可直接显示给用户。
enum SurgeMCPError: LocalizedError {
    case notConfigured
    case badEndpoint
    case insecureEndpoint
    case unauthorized
    case httpStatus(Int)
    case rpcError(String)
    case toolError(String)
    case badResponse(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没填 Surge MCP 的 Key，在 Surge 页填一下就能连 Apple TV 上的 Surge。"
        case .badEndpoint:
            return "Surge MCP 地址格式不对，检查一下 Surge 页连接设置里的地址。"
        case .insecureEndpoint:
            return "公网明文 http 不发送 Key，请把 Surge MCP 地址改成 https，或只在局域网/tailnet 内用 http。"
        case .unauthorized:
            return "Key 不对或没权限（401），检查 Surge 页连接设置里填的 Key。"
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
    /// nonisolated：策略组/请求响应解码不在主线程做。
    nonisolated func call(tool: String, arguments: [String: Any] = [:]) async throws -> Data {
        guard !key.isEmpty else { throw SurgeMCPError.notConfigured }
        guard let url = URL(string: URLCredentials.stripURLCredentials(config.endpoint)),
              let scheme = url.scheme, scheme == "https" || scheme == "http" else {
            throw SurgeMCPError.badEndpoint
        }
        guard CredentialSafety.allowsCredential(url) else {
            throw SurgeMCPError.insecureEndpoint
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
            // 上限 8MB：list_requests / 配置文本可以不小，但不能无界；
            // 超了及时断开，不让异常响应把内存吃满。渲染侧另有
            // 行数/字数封顶且不再整棵复制打码。
            (data, response) = try await BoundedHTTP.shared.fetch(
                request, limit: 8 * 1024 * 1024)
        } catch {
            throw SurgeMCPError.transport(FriendlyError.message(for: error))
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw SurgeMCPError.unauthorized }
        guard (200..<300).contains(code) else { throw SurgeMCPError.httpStatus(code) }
        return try SurgeMCPClient.extractToolJSON(from: data)
    }

    /// 调用工具并把内层 JSON 解码成模型。
    nonisolated func call<T: Decodable>(_ type: T.Type, tool: String,
                            arguments: [String: Any] = [:]) async throws -> T {
        let data = try await call(tool: tool, arguments: arguments)
        guard JSONGuard.isSafe(data) else {
            throw SurgeMCPError.badResponse("响应结构异常（嵌套过深）")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            // 不把响应原文拼进错误文案：配置类响应可能含凭据，
            // 错误文案会进界面回显。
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
        guard JSONGuard.isSafe(envelopeData) else {
            throw SurgeMCPError.badResponse("响应结构异常（嵌套过深）")
        }
        let envelope: RPCEnvelope
        do {
            envelope = try JSONDecoder().decode(RPCEnvelope.self, from: envelopeData)
        } catch {
            throw SurgeMCPError.badResponse(envelopeData.isEmpty ? "空响应" : "不是 JSON-RPC 信封")
        }
        if let rpcError = envelope.error {
            // 错误文案会进界面：先打码封顶，配置类错误可能夹凭据。
            let message = SurgeMCPStore.redactText(rpcError.message ?? "")
            throw SurgeMCPError.rpcError(
                message.isEmpty ? "未知错误（code \(rpcError.code ?? 0)）"
                                : String(message.prefix(2000)))
        }
        guard let result = envelope.result else {
            throw SurgeMCPError.badResponse("响应里没有 result")
        }
        let text = result.content?.first(where: { $0.text != nil })?.text ?? ""
        if result.isError == true {
            let message = SurgeMCPStore.redactText(text)
            throw SurgeMCPError.toolError(
                message.isEmpty ? "工具执行出错" : String(message.prefix(2000)))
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
    /// 可测速组数随 groups 一起算好发布：界面 body 每轮
    /// 逐组过滤全部选项（大组上千项）是白扫。
    @Published var testableGroupCount = 0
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
    /// refresh 代次：换 Key/地址时递增并取消在飞刷新，
    /// 旧配置的慢响应不能覆盖新配置状态。
    private var refreshGeneration = 0
    private var refreshPending = false
    /// loadRequests 代次：只应用最后一次调用的结果。
    private var requestsGeneration = 0
    /// 测速代次：只应用最后一次测速结果，旧测速不覆盖新测速。
    private var testGeneration = 0
    /// Key 内存缓存：makeClient 每轮刷新/3 秒请求轮询/每次写都调，
    /// 每次 SecItemCopyMatching 是跨进程 IPC；只在 setKey 时更新。
    /// nil = 还没读过（与读到空区分，空不反复查钥匙串）。
    private var cachedKey: String??
    /// 请求记录最多留 500 条、测速结果最多留 2000 个节点，
    /// 服务端返回再多也不无界占内存（界面也只展示最近的）。
    private static let maxRequests = 500
    private static let maxTestResults = 2000

    init() {
        config = SurgeMCPConfig.load()
        // 旧 endpoint 夹带 token 解码时已抽进钥匙串、地址剥干净，
        // 立刻回写 UserDefaults，明文不留在旧配置里。
        config.save()
        isConfigured = KeychainHelper.hasValue(key: SurgeMCPConfig.keychainKey)
        if !isConfigured {
            lastError = SurgeMCPError.notConfigured.errorDescription
        }
    }

    // MARK: - 设置（供设置页调用）

    /// 保存 / 清除 Key（空字符串 = 清除）。保存后自动刷新一次。
    func setKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // 保存失败不能假报已配置：重启后 Key 没了界面却说连着。
        guard KeychainHelper.save(trimmed, key: SurgeMCPConfig.keychainKey) else {
            lastError = "Key 没存进钥匙串，解锁手机后再试一次。"
            return
        }
        cachedKey = .some(trimmed.isEmpty ? nil : trimmed)
        isConfigured = !trimmed.isEmpty
        invalidateInFlightRefresh()
        if isConfigured {
            Task { await refresh() }
        } else {
            status = nil
            groups = []
            testableGroupCount = 0
            requests = []
            lastError = SurgeMCPError.notConfigured.errorDescription
        }
    }

    /// 改 endpoint（空字符串恢复默认）。
    func setEndpoint(_ endpoint: String) {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let extracted = URLCredentials.extract(from: trimmed)
        if let token = extracted.token, !token.isEmpty {
            setKey(token)
        }
        config.endpoint = extracted.cleaned.isEmpty
            ? SurgeMCPConfig.defaultEndpoint : extracted.cleaned
        invalidateInFlightRefresh()
        if isConfigured { Task { await refresh() } }
    }

    /// 换 Key/地址：取消在飞刷新并递增代次，旧响应回来也不发布。
    private func invalidateInFlightRefresh() {
        refreshGeneration += 1
        refreshTask?.cancel()
        refreshTask = nil
        requestsGeneration += 1
        testGeneration += 1
    }

    // MARK: - 读取

    /// 拉状态 + 策略组。已有一轮在跑时直接等它，不重复发请求
    /// （下拉刷新、写后自动刷新经常撞在一起）。
    func refresh() async {
        if let refreshTask {
            // 不直接返回装作刷完：标记待刷，等本轮结束补刷一轮
            // （写后刷新/下拉刷新撞上在飞刷新时尤其重要）。
            refreshPending = true
            await refreshTask.value
            if refreshPending {
                refreshPending = false
                await refresh()
            }
            return
        }
        let generation = refreshGeneration
        let task = Task { @MainActor in
            await self.performRefresh(generation: generation)
        }
        refreshTask = task
        await task.value
        if refreshTask == task { refreshTask = nil }
    }

    private func performRefresh(generation: Int) async {
        guard let client = makeClient() else { return }
        // 加载态延迟 400ms 才发布：快刷新（局域网几十 ms）
        // 不再每轮把整页禁用/重绘两次，滑动不被打断；
        // 慢刷新照常显示正在连接。用户主动写/测速仍即时。
        let loadingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self,
                  generation == self.refreshGeneration,
                  !self.isLoading else { return }
            self.isLoading = true
        }
        defer { loadingTask.cancel() }
        // 旧代次结束不能把新一轮的 loading 关掉。
        defer { if generation == refreshGeneration { isLoading = false } }
        // 面包屑（同步落盘）：打开约 3 秒闪退时，日志停在哪行
        // 就能区分崩在请求中/解析/发布渲染哪一步。
        AppLog.log("Surge刷新", "开始拉状态与策略组")
        do {
            // 状态与策略组并行拉，不串行等两轮往返。
            async let fetchedStatus = client.call(SurgeStatus.self, tool: "get_status")
            async let fetchedGroups = client.call(SurgePolicyGroupList.self,
                                                  tool: "list_policy_groups")
            // 两份都拿到才一起发布：一份成功一份失败时不把新状态
            // 配旧策略组展示（模式/选中会互相矛盾）。
            let newStatus = try await fetchedStatus
            AppLog.log("Surge刷新", "状态已回来")
            let newGroups = Self.sanitizedGroups(try await fetchedGroups.groups)
            AppLog.log("Surge刷新",
                       "策略组已回来（\(newGroups.count) 组），准备发布")
            // 期间换了 Key/地址：旧配置结果丢弃，不覆盖新状态。
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            // 内容没变不发布：uptime 每轮都变，忽略它比对，
            // 否则每次下拉/写后刷新都整页重绘一遍。
            // 「已运行」粒度是分钟，状态真变或跨分钟时自然更新。
            var probe = newStatus
            probe.uptime = status?.uptime
            let statusChanged = probe != status
            if statusChanged { status = newStatus }
            if newGroups != groups {
                groups = newGroups
                testableGroupCount = newGroups.filter {
                    $0.options.contains { !$0.isGroup && $0.enabled }
                }.count
            }
            if lastError != nil { lastError = nil }
            if statusChanged || lastUpdatedAt == nil
                || Date().timeIntervalSince(lastUpdatedAt!) >= 60 {
                lastUpdatedAt = Date()
            }
            AppLog.log("Surge刷新", "发布完成")
        } catch {
            if !Task.isCancelled, generation == refreshGeneration {
                lastError = SurgeMCPStore.friendly(error)
                AppLog.error("Surge刷新", lastError ?? "")
            }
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
    /// silent 时不拨 isLoading：实时轮询不让整页按钮/状态闪烁禁用。
    func loadRequests(failedOnly: Bool = false, silent: Bool = false) async {
        guard let client = makeClient() else { return }
        requestsGeneration += 1
        let generation = requestsGeneration
        if !silent { isLoading = true }
        defer {
            if !silent, generation == requestsGeneration { isLoading = false }
        }
        // 面包屑：0.12.47 日志停在「Surge 发布完成」之后、
        // 「请求列表已回来」之前，崩点就在这一段。首轮加载
        // （requests 还空）静默轮询也记，之后 3 秒轮询不刷日志。
        let logThisRound = !silent || requests.isEmpty
        if logThisRound {
            AppLog.log("Surge请求",
                       "开始拉请求列表（failedOnly=\(failedOnly)）")
        }
        do {
            // 必须带 limit+scope=recent：不带时服务端默认拉
            // 全部请求历史，TV 上跑久了是几千上万条、响应几 MB，
            // 下载+解码+发布整条链都在启动后几秒内压上来，
            // 是 0.12.47 打开约 5 秒闪退的头号嫌疑。界面只展示
            // 最近 30 条，拉 100 条足够（失败过滤后再截）。
            var arguments: [String: Any] = ["limit": 100, "scope": "recent"]
            if failedOnly { arguments["failed_only"] = true }
            var list = try await client.call(SurgeRequestList.self, tool: "list_requests",
                                             arguments: arguments).requests
            if logThisRound {
                AppLog.log("Surge请求",
                           "请求列表已回来（原始 \(list.count) 条），准备发布")
            }
            if failedOnly { list = list.filter(\.failed) }
            // 期间又发起过更新的加载：旧结果丢弃，不覆盖新筛选。
            guard generation == requestsGeneration else { return }
            // 3 秒轮询内容没变不发布，整页不跟着重绘。
            let capped = Array(list.prefix(Self.maxRequests))
            if capped != requests { requests = capped }
            if lastError != nil { lastError = nil }
            if logThisRound {
                AppLog.log("Surge请求", "请求列表发布完成（\(capped.count) 条）")
            }
        } catch {
            if logThisRound, generation == requestsGeneration {
                AppLog.error("Surge请求",
                             SurgeMCPStore.friendly(error))
            }
            guard generation == requestsGeneration, !silent else { return }
            lastError = SurgeMCPStore.friendly(error)
        }
    }

    /// 给一批节点测速，结果进 testResults 并返回。失败返回空数组、错误进 lastError。
    @discardableResult
    func testPolicies(names: [String]) async -> [SurgePolicyTestResult] {
        // 去重 + 封顶 512，名单不无界膨胀。
        var seen = Set<String>()
        let names = names.filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(512).map { $0 }
        guard !names.isEmpty, let client = makeClient() else { return [] }
        testGeneration += 1
        let generation = testGeneration
        isLoading = true
        defer { if generation == testGeneration { isLoading = false } }
        do {
            let results = try await client.call(SurgePolicyTestResultList.self,
                                                tool: "test_policies",
                                                arguments: ["policies": names]).results
            // 期间发起了更新的测速/换了 Key：旧结果不发布。
            guard generation == testGeneration else { return [] }
            // 先攒本地再一次赋值：逐个赋值每个都发布一次，
            // 测 100 个节点就是 100 次全树失效。
            var merged = testResults
            for result in results where !result.name.isEmpty {
                merged[result.name] = result
            }
            // 节点改名/换订阅后旧名字会一直留在字典里，封顶：
            // 超了只保留本轮结果，旧的整批丢掉。
            if merged.count > Self.maxTestResults {
                merged = Dictionary<String, SurgePolicyTestResult>(
                    results.filter { !$0.name.isEmpty }.map { ($0.name, $0) },
                    uniquingKeysWith: { _, last in last })
            }
            if merged != testResults { testResults = merged }
            if lastError != nil { lastError = nil }
            return results
        } catch {
            // 用户取消测速不是故障，不弹错误横幅；旧代次错误不覆盖。
            if !Task.isCancelled, generation == testGeneration {
                lastError = SurgeMCPStore.friendly(error)
            }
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
        // 渲染放后台：大结果 JSON 解析+翻译不卡主线程。
        return await Task.detached(priority: .userInitiated) {
            SurgeMCPStore.renderResult(data)
        }.value
    }

    /// 结果渲染成人话（2026-12-27 用户要求）：不再甩原始
    /// JSON 代码，字段名翻中文、布尔/枚举/字节/时长格式化，
    /// 一行一条「名称：值」，嵌套缩进，数组报总数并逐项列。
    /// 敏感字段照旧打码，行数封顶防大结果卡界面。
    /// nonisolated：纯函数不碰主线程状态，executeTool 在
    /// Task.detached 后台调用；类是 @MainActor，不标会编译不过。
    nonisolated static func renderResult(_ data: Data) -> String {
        if JSONGuard.isSafe(data),
           let object = try? JSONSerialization.jsonObject(with: data) {
            var lines: [String] = []
            describe(object, key: nil, depth: 0, into: &lines)
            if lines.count > 400 {
                lines = Array(lines.prefix(400))
                lines.append("…（内容太多，只显示前 400 行）")
            }
            let text = lines.joined(separator: "\n")
            return text.isEmpty ? "执行成功，没有返回内容。" : text
        }
        var text = redactText(String(decoding: data.prefix(64 * 1024), as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 20000 {
            text = String(text.prefix(20000)) + "\n…（结果太长，只显示前 20000 字）"
        }
        return text.isEmpty ? "执行成功，没有返回内容。" : text
    }

    nonisolated private static let keyNames: [String: String] = [
        "version": "版本", "profile": "当前配置", "mode": "出站模式",
        "uptime": "已运行", "device-name": "设备名", "deviceName": "设备名",
        "device_name": "设备名", "features": "功能开关", "name": "名称",
        "type": "类型", "policy": "策略", "group": "策略组",
        "selected": "当前选择", "current": "当前", "latency": "延迟",
        "delay": "延迟", "download": "下载", "upload": "上传",
        "bytes": "字节数", "count": "数量", "total": "总计",
        "success": "成功", "failed": "失败", "error": "错误",
        "message": "说明", "host": "主机", "domain": "域名",
        "ip": "IP 地址", "port": "端口", "protocol": "协议",
        "rule": "规则", "action": "动作", "status": "状态",
        "online": "在线", "time": "时间", "date": "日期",
        "start": "开始", "end": "结束", "duration": "时长",
        "cpu": "CPU", "memory": "内存", "disk": "磁盘",
        "dns": "DNS", "cache": "缓存", "connection": "连接",
        "connections": "连接数", "request": "请求", "requests": "请求数",
        "response": "响应", "url": "链接", "path": "路径",
        "method": "方法", "code": "状态码", "size": "大小",
        "speed": "速度", "traffic": "流量", "interface": "接口",
        "gateway": "网关", "subnet": "子网", "ssid": "Wi-Fi 名称",
        "signal": "信号", "channel": "信道", "battery": "电量",
        "temperature": "温度", "process": "进程", "enabled": "已启用",
        "disabled": "已禁用", "result": "结果", "results": "结果",
        "value": "值", "key": "键", "id": "编号", "index": "序号",
        "address": "地址", "server": "服务器", "client": "客户端",
        "source": "来源", "destination": "目标", "target": "目标",
        "created": "创建时间", "updated": "更新时间",
        "expires": "过期时间", "expiry": "过期时间",
        "available": "可用", "used": "已用", "free": "空闲",
        "percent": "百分比", "usage": "用量", "limit": "上限",
        "average": "平均", "max": "最大", "min": "最小",
        "sent": "已发送", "received": "已接收", "lost": "丢失",
        "timeout": "超时", "retry": "重试", "level": "等级",
        "log": "日志", "logs": "日志", "event": "事件",
        "events": "事件", "module": "模块", "modules": "模块",
        "script": "脚本", "scripts": "脚本", "note": "备注",
        "description": "说明", "detail": "详情", "details": "详情",
        "list": "列表", "items": "项目", "data": "数据",
        "info": "信息", "summary": "汇总", "history": "历史",
        "records": "记录", "record": "记录", "active": "活跃",
        "inactive": "不活跃", "running": "运行中", "stopped": "已停止",
    ]

    nonisolated private static let valueNames: [String: String] = [
        "direct": "直连", "proxy": "代理", "rule": "规则",
        "global": "全局", "enabled": "已启用", "disabled": "已禁用",
        "on": "开", "off": "关", "success": "成功", "failed": "失败",
        "ok": "正常", "error": "错误", "unknown": "未知",
        "auto": "自动", "manual": "手动", "reject": "拒绝",
        "allow": "允许", "online": "在线", "offline": "离线",
        "running": "运行中", "stopped": "已停止", "true": "是",
        "false": "否", "yes": "是", "no": "否", "none": "无",
        "default": "默认", "custom": "自定义",
    ]

    nonisolated private static func describe(_ value: Any, key: String?,
                                 depth: Int, into lines: inout [String]) {
        guard lines.count <= 420, depth <= 6 else { return }
        let indent = String(repeating: "  ", count: depth)
        let label = key.map { keyNames[$0] ?? keyNames[$0.lowercased()] ?? $0 }
        // 打码内联做，不再先把整棵 JSON 复制一遍再渲染：
        // 大响应内存直接减半。敏感键整值遮掉不展开。
        if let key, isSensitive(key) {
            lines.append(label.map { "\(indent)\($0)：•••" } ?? "\(indent)•••")
            return
        }
        if let dict = value as? [String: Any] {
            if let label { lines.append("\(indent)\(label)：") }
            if dict.isEmpty { lines.append("\(indent)（空）"); return }
            // 键数封顶：异常响应几万键不全量排序展开。
            let keys = Array(dict.keys.prefix(500)).sorted()
            for k in keys {
                if lines.count > 420 { break }
                describe(dict[k]!, key: k,
                         depth: label == nil ? depth : depth + 1,
                         into: &lines)
            }
            if dict.count > keys.count {
                lines.append("\(indent)  …还有 \(dict.count - keys.count) 项未显示")
            }
            return
        }
        if let array = value as? [Any] {
            let head = label.map { "\(indent)\($0)（共 \(array.count) 项）：" }
                ?? "\(indent)共 \(array.count) 项："
            lines.append(head)
            for item in array.prefix(50) {
                if item is [String: Any] || item is [Any] {
                    describe(item, key: nil, depth: depth + 1, into: &lines)
                } else {
                    lines.append("\(indent)  · \(scalarText(item, key: key))")
                }
            }
            if array.count > 50 {
                lines.append("\(indent)  …还有 \(array.count - 50) 项未显示")
            }
            return
        }
        let text = scalarText(value, key: key)
        lines.append(label.map { "\(indent)\($0)：\(text)" } ?? "\(indent)\(text)")
    }

    nonisolated private static func scalarText(_ value: Any, key: String?) -> String {
        // JSONSerialization 的布尔是 NSNumber 子类，用 CF 类型区分，
        // 否则数字 1/0 会被误读成是/否。
        if CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(),
           let bool = value as? Bool {
            return bool ? "是" : "否"
        }
        if let number = value as? NSNumber {
            let d = number.doubleValue
            let k = (key ?? "").lowercased()
            if k.contains("uptime") || k.contains("duration") {
                return durationText(d)
            }
            if k.contains("byte") || k == "size" || k.contains("traffic") {
                return bytesText(d)
            }
            if k.contains("latency") || k.contains("delay") || k.hasSuffix("ms") {
                return "\(trimmed(d)) ms"
            }
            if k.contains("percent") || k.hasSuffix("usage") {
                return "\(trimmed(d))%"
            }
            return trimmed(d)
        }
        if let string = value as? String {
            let capped = string.count > 2000
                ? String(string.prefix(2000)) + "…" : string
            return valueNames[capped.lowercased()] ?? redactText(capped)
        }
        if value is NSNull { return "无" }
        return "\(value)"
    }

    nonisolated private static func trimmed(_ d: Double) -> String {
        guard d.isFinite else { return "—" }
        if d == d.rounded(), abs(d) < 1e15 { return String(Int(d)) }
        return String(format: "%.2f", d)
    }

    nonisolated private static func durationText(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "—" }
        let total = Int(min(max(0, seconds), 86400 * 36500))
        let days = total / 86400, hours = total % 86400 / 3600
        let minutes = total % 3600 / 60
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分钟" }
        if minutes > 0 { return "\(minutes) 分钟" }
        return "\(total) 秒"
    }

    nonisolated private static func bytesText(_ bytes: Double) -> String {
        guard bytes.isFinite else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = abs(bytes), unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024; unit += 1
        }
        return "\(trimmed(value)) \(units[unit])"
    }

    nonisolated private static let sensitiveKeys = ["password", "passwd", "psk", "secret",
                                        "token", "apikey", "api_key",
                                        "private", "credential", "auth",
                                        "session", "passphrase", "preshared", "uuid", "username",
                                        "authorization", "cookie"]
    nonisolated private static func isSensitive(_ key: String) -> Bool {
        let lower = key.lowercased()
        return sensitiveKeys.contains { lower.contains($0) }
            || lower == "key" || lower.hasSuffix("-key") || lower.hasSuffix("_key")
    }
    /// 配置文本打码：password= / psk= / token= 等整行值遮掉，
    /// 以及 URL 里的 user:pass@。只遮值，保留结构方便看。
    /// 打码正则只编译一次：AppLog 每行面包屑都调 redactText，
    /// 每行现编译 6 条正则纯属主线程白耗。
    nonisolated private static let redactRegexes: [(NSRegularExpression, String)] = {
        let patterns = [
            // Authorization/Cookie 整行遮（Basic/Digest/多 cookie
            // 只遮第一段会留凭据本体）。
            "(?i)(authorization|cookie)(\\s*[:=]\\s*)[^\\n]+",
            "(?i)(bearer|basic)\\s+[A-Za-z0-9._~+/=-]+",
            "(?i)(password|passwd|psk|secret|token|api[-_]?key|private[-_]?key|preshared[-_]?key|passphrase|x[-_]?key|auth|session|sig|uuid|username|user[-_]?name)(\\s*[:=]\\s*)(\"[^\"]*\"|'[^']*'|[^\\s,;]+)",
            // 任意 scheme://userinfo@（vless://uuid@、trojan://pass@）
            "(://)[^/@\\s]+@",
            // 裸 UUID（无键名时也遮：VMess/VLESS 的 uuid 本体）
            "\\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\\b",
            // 裸 JWT
            "\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\b",
        ]
        return patterns.compactMap { pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern)
            else { return nil }
            let template = pattern.hasPrefix("(://)") ? "$1•••@"
                : pattern.hasPrefix("(?i)(bearer") || pattern.hasPrefix("\\b")
                    ? "•••" : "$1$2•••"
            return (regex, template)
        }
    }()
    nonisolated static func redactText(_ text: String) -> String {
        var out = text
        for (regex, template) in redactRegexes {
            let range = NSRange(out.startIndex..., in: out)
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
        AppLog.log("Surge写操作", tool)
        isWriting = true
        defer { isWriting = false }
        isLoading = true
        do {
            _ = try await client.call(tool: tool, arguments: arguments)
        } catch {
            isLoading = false
            lastError = SurgeMCPStore.friendly(error)
            AppLog.error("Surge写操作", "\(tool)：\(lastError ?? "")")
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
        if cachedKey == nil {
            cachedKey = KeychainHelper.load(key: SurgeMCPConfig.keychainKey)
        }
        guard let key = cachedKey ?? nil, !key.isEmpty else {
            if isConfigured { isConfigured = false }
            let message = SurgeMCPError.notConfigured.errorDescription
            if lastError != message { lastError = message }
            return nil
        }
        if !isConfigured { isConfigured = true }
        return SurgeMCPClient(config: config, key: key)
    }

    private static func friendly(_ error: Error) -> String {
        if let surgeError = error as? SurgeMCPError {
            return surgeError.errorDescription ?? "Surge MCP 出错了"
        }
        return FriendlyError.message(for: error)
    }
}
