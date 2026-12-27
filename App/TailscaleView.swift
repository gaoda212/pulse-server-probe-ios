import SwiftUI

// MARK: - Tailscale 监控
//
// 数据来源，Agent 优先、默认接好不用填：
// 1. 任一已添加设备的 Agent 在 metrics JSON 里上报 tailscale 字段
//    （self/peers，见 MetricsParser.parseTailscale），有延迟/直连/DERP/流量，最全。
// 2. 默认源：直连 nanopi-r2s Agent 的 /tailscale 只读端点
//    （局域网 192.168.5.10 / tailnet 100.94.109.120，Agent 侧
//    仅私网来源免 token），没添加设备也直接有数据。
// 3. 备选源：用户在本页配置 tailnet + API Key 后，拉
//    api.tailscale.com 的 devices 列表（只有在线/IP/OS/首选 DERP，
//    没有直连地址和流量，如实标注，不编造）。
// API Key 只存 Keychain（key = "tailscaleAPIKey"），tailnet 存 UserDefaults。

enum TailscaleAPIConfig {
    static let keychainKey = "tailscaleAPIKey"
    static let tailnetDefaultsKey = "tailscaleTailnet"
    /// "-" = API Key 所属的默认 tailnet，Tailscale API 官方支持的写法。
    static let defaultTailnet = "-"

    static var tailnet: String {
        let saved = UserDefaults.standard.string(forKey: tailnetDefaultsKey)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? defaultTailnet : saved
    }
    static var isConfigured: Bool { KeychainHelper.hasValue(key: keychainKey) }

    static func save(tailnet: String, apiKey: String?) {
        let trimmed = tailnet.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(trimmed.isEmpty ? defaultTailnet : trimmed,
                                  forKey: tailnetDefaultsKey)
        if let apiKey {
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { KeychainHelper.save(key, key: keychainKey) }
        }
    }
    static func clear() {
        KeychainHelper.delete(key: keychainKey)
        UserDefaults.standard.removeObject(forKey: tailnetDefaultsKey)
    }
}

enum TailscaleAPIError: LocalizedError {
    case notConfigured
    case unauthorized
    case tailnetNotFound
    case httpStatus(Int)
    case badResponse
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没配置 Tailscale API，点右上角齿轮填 tailnet 和 API Key。"
        case .unauthorized:
            return "API Key 不对或已过期（401），去 Tailscale 后台重新生成一个再填。"
        case .tailnetNotFound:
            return "找不到这个 tailnet（404），检查 tailnet 填得对不对，或留空用默认。"
        case .httpStatus(let code):
            return "Tailscale API 返回 HTTP \(code)，稍后再试。"
        case .badResponse:
            return "Tailscale API 返回的数据看不懂，稍后再试。"
        case .transport(let message):
            return "连不上 api.tailscale.com：\(message)。"
        }
    }
}

/// Tailscale 官方 API 备选源：GET /api/v2/tailnet/{tailnet}/devices?fields=all
/// fields=all 才带 clientConnectivity（首选 DERP 区域与各区域延迟）。
enum TailscaleAPIClient {
    static func fetchStatus() async throws -> TailscaleStatus {
        guard let key = KeychainHelper.load(key: TailscaleAPIConfig.keychainKey),
              !key.isEmpty else { throw TailscaleAPIError.notConfigured }
        let tailnet = TailscaleAPIConfig.tailnet
        // urlPathAllowed 放行 /，tailnet 里带斜杠会改掉请求路径；
        // 只放行域名/tailnet 名实际会用到的字符。
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-._~@"))
        let encoded = tailnet.addingPercentEncoding(
            withAllowedCharacters: allowed) ?? tailnet
        guard let url = URL(string:
            "https://api.tailscale.com/api/v2/tailnet/\(encoded)/devices?fields=all")
        else { throw TailscaleAPIError.badResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            // fields=all 在大 tailnet 下不小，16MB 上限封顶。
            (data, response) = try await BoundedHTTP.shared.fetch(
                request, limit: 16 * 1024 * 1024)
        } catch {
            throw TailscaleAPIError.transport(FriendlyError.message(for: error))
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw TailscaleAPIError.unauthorized }
        if code == 404 { throw TailscaleAPIError.tailnetNotFound }
        guard (200..<300).contains(code) else { throw TailscaleAPIError.httpStatus(code) }
        guard let status = parseDevices(data: data) else {
            throw TailscaleAPIError.badResponse
        }
        return status
    }

    /// devices 数组 -> TailscaleStatus。API 没有 self 概念，全部放 peers；
    /// 在线看 connectedToControl，lastSeen 在线时会被 API 省略。
    static func parseDevices(data: Data) -> TailscaleStatus? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = obj["devices"] as? [Any] else { return nil }
        var status = TailscaleStatus(source: "api")
        // 与 Agent 源同口径封顶 1000 台，16MB 响应不无界展开。
        status.peers = devices.prefix(1000).compactMap { raw -> TailscalePeer? in
            guard let d = raw as? [String: Any] else { return nil }
            var peer = TailscalePeer()
            peer.hostname = MetricsParser.str(d, ["hostname"])
            peer.dnsName = MetricsParser.str(d, ["name"])
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if let addresses = d["addresses"] as? [Any] {
                peer.ips = addresses.prefix(16).compactMap { $0 as? String }
                    .filter { !$0.isEmpty }.map { String($0.prefix(64)) }
            }
            peer.os = MetricsParser.str(d, ["os"])
            peer.lastSeen = MetricsParser.parseTailscaleDate(d["lastSeen"])
            if d["connectedToControl"] != nil {
                peer.online = MetricsParser.bool(d, ["connectedToControl"])
            } else if let lastSeen = peer.lastSeen {
                // 老响应没有 connectedToControl 时，10 分钟内见过算在线。
                peer.online = Date().timeIntervalSince(lastSeen) < 600
            }
            peer.active = peer.online
            // 广播默认路由 = 能当出口节点（API 不报当前是否正被用作出口）。
            let routes = (d["advertisedRoutes"] as? [Any] ?? [])
                .compactMap { $0 as? String }
            peer.exitNode = routes.contains("0.0.0.0/0") || routes.contains("::/0")
            if let connectivity = d["clientConnectivity"] as? [String: Any] {
                peer.preferredDERP = MetricsParser.str(connectivity, ["derp"])
                if let latency = connectivity["latency"] as? [String: Any] {
                    // latency 是各 DERP 区域延迟表，取最小值当参考延迟。
                    let values = latency.values.compactMap { entry -> Double? in
                        guard let entry = entry as? [String: Any] else { return nil }
                        return MetricsParser.num(entry, ["latencyMs", "latency_ms"])
                    }
                    peer.latencyMs = values.filter { $0.isFinite }
                        .min().map { min(max($0, 0), 600_000) }
                }
            }
            return peer
        }
        return status
    }
}

/// 默认源：nanopi-r2s Agent /tailscale，局域网优先、tailnet 兜底。
/// 不用用户填地址/token/API，打开页面就拉。
enum DefaultTailscaleAgentClient {
    static let endpoints = [
        "http://192.168.5.10:9100/tailscale",
        "http://100.94.109.120:9100/tailscale",
    ]

    static func fetchStatus() async -> TailscaleStatus? {
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 4
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await BoundedHTTP.shared.fetch(
                    request, limit: 2 * 1024 * 1024),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data)
                      as? [String: Any],
                  let status = MetricsParser.parseTailscale(obj["tailscale"])
            else { continue }
            return status
        }
        return nil
    }
}

// MARK: - 页面

struct TailscaleView: View {
    @EnvironmentObject var store: ServerStore
    @State private var apiStatus: TailscaleStatus?
    @State private var defaultStatus: TailscaleStatus?
    @State private var loadingDefault = false
    @State private var apiError: String?
    @State private var loadingAPI = false
    @State private var showingSettings = false
    /// 配置指纹（tailnet + 是否有 Key）：设置页改完回来据此决定要不要重拉 API。
    @State private var loadedConfigFingerprint = ""
    @State private var lastAPIAttempt: Date?

    private var configFingerprint: String {
        "\(TailscaleAPIConfig.tailnet)|\(TailscaleAPIConfig.isConfigured)"
    }

    /// Agent 来源：本站设备优先，其次全部设备，任一带 tailscale 的即可。
    private var agentSource: (serverName: String, status: TailscaleStatus)? {
        // 不拼 siteServers + servers 新数组（body 每次求值都分配），
        // 两段顺序扫，语义不变。
        for server in store.siteServers {
            if let status = store.metrics[server.id]?.tailscale, !status.isEmpty {
                return (server.name, status)
            }
        }
        for server in store.servers {
            if let status = store.metrics[server.id]?.tailscale, !status.isEmpty {
                return (server.name, status)
            }
        }
        return nil
    }

    var body: some View {
        let agent = agentSource
        let status = agent?.status ?? defaultStatus ?? apiStatus
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                if let status, !status.isEmpty {
                    summary(status, sourceText: agent.map { "Agent · \($0.serverName) 上报" }
                        ?? (defaultStatus != nil
                            ? "Agent · nanopi-r2s 上报（默认）"
                            : "Tailscale API"))
                    SectionHeader(title: "设备", trailing: "\(status.totalCount) 台")
                    ForEach(sortedPeers(status)) { peer in
                        TailscalePeerRow(peer: peer).equatable()
                    }
                    if status.source == "api" {
                        Text("API 来源没有直连地址和流量数据，延迟为到最近 DERP 区域的参考值；"
                             + "想看直连/DERP 与每台流量，让一台设备的 Agent 上报 tailscale 字段。")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    emptyState
                }
                if let apiError, agent == nil {
                    Label(apiError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PulseLayout.cardPadding)
                        .plainCard()
                }
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            .padding(.bottom, 72)
        }
        .pulsePage()
        .navigationTitle("Tailscale")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { SettingsGearLink() }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 0) {
                    PulseIconButton(systemImage: "arrow.clockwise", label: "刷新") {
                        Task { await refreshAll() }
                    }
                    Button { showingSettings = true } label: {
                        Text("API 设置").font(.subheadline.weight(.semibold))
                            .frame(minHeight: PulseLayout.iconButtonSize)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Tailscale API 设置")
                }
            }
        }
        .refreshable { await refreshAll() }
        .task {
            await loadDefaultIfNeeded()
            await loadAPIIfNeeded()
        }
        .onChange(of: store.metrics) { _ in
            // Agent 数据到了就不用 API；Agent 一直没有且已配置 API 时补拉一次。
            Task { await loadAPIIfNeeded() }
        }
        .fullScreenCover(isPresented: $showingSettings, onDismiss: {
            Task { await loadAPIIfNeeded(force: true) }
        }) {
            TailscaleSettingsView()
        }
    }

    /// 本机置顶，其次在线优先、活跃优先，最后按名称。
    private func sortedPeers(_ status: TailscaleStatus) -> [TailscalePeer] {
        // agent 若把本机也放进 peers，按 id 去重（保留 self 那份），
        // 否则 ForEach id 重复会串行。
        var seen = Set<String>()
        let unique = status.allPeers.filter { seen.insert($0.id).inserted }
        return unique.sorted { a, b in
            if a.isSelf != b.isSelf { return a.isSelf }
            if a.online != b.online { return a.online }
            if a.active != b.active { return a.active }
            return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
        }
    }

    private func summary(_ status: TailscaleStatus, sourceText: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("tailnet 设备").font(.title3.bold())
                    Text("数据来源：\(sourceText)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                StatusPill(online: status.onlineCount > 0).equatable()
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(status.onlineCount)")
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("/ \(status.totalCount) 台在线")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if loadingAPI {
                    ProgressView()
                }
            }
            HStack(spacing: 8) {
                StatTile(title: "直连", value: "\(status.directCount) 台").equatable()
                StatTile(title: "DERP 中继", value: "\(status.relayedCount) 台").equatable()
                StatTile(title: "离线",
                         value: "\(status.totalCount - status.onlineCount) 台").equatable()
                StatTile(title: "出口节点", value: "\(status.exitNodeCount) 台").equatable()
            }
        }
        .padding(PulseLayout.cardPadding)
        .heroGlass()
    }

    private var emptyState: some View {
        VStack(spacing: PulseLayout.cardSpacing) {
            EmptyStateCard(
                systemImage: "point.3.connected.trianglepath.dotted",
                title: loadingDefault ? "正在连接 nanopi-r2s Agent…" : "还没有 Tailscale 数据",
                message: "已默认直连 nanopi-r2s 的 Agent 拉取（局域网与 tailnet "
                    + "两个地址），不用填 API。拉不到时确认手机在家中网络或 "
                    + "Tailscale 已连接、R2S 在线，再点重新拉取。",
                actionTitle: "重新拉取") {
                    Task { await refreshAll() }
                }
            if TailscaleAPIConfig.isConfigured {
                Button(loadingAPI ? "正在拉取…" : "重新拉取 Tailscale API") {
                    Task { await loadAPIIfNeeded(force: true) }
                }
                .buttonStyle(PulseSecondaryButtonStyle())
                .disabled(loadingAPI)
            }
        }
    }

    @MainActor
    private func refreshAll() async {
        await store.refresh()
        await loadDefaultIfNeeded(force: true)
        await loadAPIIfNeeded(force: true)
    }

    /// 默认源拉取：已添加设备 Agent 有数据就不拉；拉到后保留，
    /// 手动刷新才强制更新（Agent 侧 15 秒缓存，频繁拉没意义）。
    @MainActor
    private func loadDefaultIfNeeded(force: Bool = false) async {
        guard agentSource == nil, !loadingDefault else { return }
        if !force && defaultStatus != nil { return }
        loadingDefault = true
        defer { loadingDefault = false }
        if let status = await DefaultTailscaleAgentClient.fetchStatus() {
            defaultStatus = status
        }
    }

    /// 只有 Agent 没数据且配置了 API 时才拉备选源；
    /// force 时（手动刷新/改完设置）配置变了或还没拉到才重拉，避免重复请求。
    @MainActor
    private func loadAPIIfNeeded(force: Bool = false) async {
        guard agentSource == nil, defaultStatus == nil,
              TailscaleAPIConfig.isConfigured, !loadingAPI else { return }
        // 非强制（进页面/metrics 变化）且已拉到、配置没变就不重复请求；
        // 强制（手动刷新/改完设置）总是重拉拿新数据。
        if !force && apiStatus != nil && loadedConfigFingerprint == configFingerprint { return }
        // API 失败后非手动触发不重试：metrics 每轮变化都会走到这里，
        // 不节流会每 30 秒打一次 api.tailscale.com。
        if !force, apiStatus == nil, let lastAPIAttempt,
           Date().timeIntervalSince(lastAPIAttempt) < 300 { return }
        lastAPIAttempt = Date()
        loadingAPI = true
        defer { loadingAPI = false }
        do {
            apiStatus = try await TailscaleAPIClient.fetchStatus()
            apiError = nil
            loadedConfigFingerprint = configFingerprint
        } catch {
            apiError = (error as? LocalizedError)?.errorDescription
                ?? FriendlyError.message(for: error)
            loadedConfigFingerprint = configFingerprint
        }
    }
}

// MARK: - 设备行

struct TailscalePeerRow: View, Equatable {
    let peer: TailscalePeer

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(peer.online ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                Text(peer.displayName).font(.headline).lineLimit(1)
                if peer.isSelf { badge("本机", color: NexusPalette.cyan) }
                if peer.exitNode { badge("出口节点", color: .orange) }
                Spacer(minLength: 8)
                Text(peer.connectionText)
                    .font(.caption.bold())
                    .foregroundStyle(peer.isDirect ? Color.green
                                     : peer.isRelayed ? Color.orange
                                     : peer.online ? Color.secondary : Color.red)
                    .lineLimit(1)
            }
            if !peer.dnsName.isEmpty && peer.dnsName != peer.displayName {
                Text(peer.dnsName)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 12) {
                if !peer.ips.isEmpty {
                    Label(peer.ips.joined(separator: " · "), systemImage: "number")
                        .lineLimit(1)
                }
                if !peer.os.isEmpty {
                    Label(peer.os, systemImage: "desktopcomputer").lineLimit(1)
                }
                Spacer(minLength: 0)
                if let latency = peer.latencyMs, peer.online {
                    Text("\(Int(latency.rounded())) ms")
                        .bold()
                        .foregroundStyle(latency < 50 ? Color.green
                                         : latency < 150 ? Color.orange : Color.red)
                }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            HStack(spacing: 12) {
                if peer.rxBytes != nil || peer.txBytes != nil {
                    Label(bytes(peer.rxBytes), systemImage: "arrow.down")
                    Label(bytes(peer.txBytes), systemImage: "arrow.up")
                }
                if !peer.curAddr.isEmpty {
                    Label(peer.curAddr, systemImage: "link").lineLimit(1)
                } else if peer.relay.isEmpty && !peer.preferredDERP.isEmpty && peer.online {
                    Label("DERP 区域 \(peer.preferredDERP)", systemImage: "antenna.radiowaves.left.and.right")
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if !peer.online, let lastSeen = peer.lastSeen {
                    Text("最后在线 \(Self.relativeFormatter.localizedString(for: lastSeen, relativeTo: Date()))")
                        .lineLimit(1)
                } else if peer.active && !peer.isSelf {
                    Text("活跃连接").foregroundStyle(.green)
                }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(peer.displayName)，\(peer.online ? "在线" : "离线")，\(peer.connectionText)")
    }

    private func badge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption2.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

// MARK: - API 设置（全屏表单，同 Surge 连接设置口径）

struct TailscaleSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var tailnet: String
    @State private var keyInput = ""
    @State private var hasSavedKey: Bool

    init() {
        let saved = TailscaleAPIConfig.tailnet
        _tailnet = State(initialValue: saved == TailscaleAPIConfig.defaultTailnet ? "" : saved)
        _hasSavedKey = State(initialValue: TailscaleAPIConfig.isConfigured)
    }

    private var keyIssue: String? {
        if keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasSavedKey {
            return "API Key 还没填。在 Tailscale 后台 Settings → Keys 里生成，只读权限即可。"
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("tailnet（留空 = API Key 所属）", text: $tailnet,
                              prompt: Text("例如 example.com 或 tailxxxx.ts.net"))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .frame(minHeight: PulseLayout.iconButtonSize)
                    SecureField(hasSavedKey ? "API Key（已保存，留空不改）" : "API Key",
                                text: $keyInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: PulseLayout.iconButtonSize)
                } header: {
                    Text("Tailscale API（备选数据源）")
                } footer: {
                    Text("Agent 上报了 tailscale 字段时优先用 Agent 的数据（含直连/DERP、"
                         + "延迟、流量）；没有时才用这里的 API 拉设备列表。"
                         + "API Key 只存在手机钥匙串里，不会显示出来，也不会跟配置一起导出。")
                }
                if let keyIssue {
                    Section {
                        Label(keyIssue, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).font(.footnote)
                    }
                }
                if hasSavedKey {
                    Section {
                        Button("清除 Tailscale API 配置", role: .destructive) {
                            TailscaleAPIConfig.clear()
                            hasSavedKey = false
                            keyInput = ""
                            tailnet = ""
                        }
                        .frame(minHeight: PulseLayout.iconButtonSize)
                    }
                }
            }
            .pulsePage()
            .navigationTitle("Tailscale API 设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minWidth: PulseLayout.iconButtonSize,
                               minHeight: PulseLayout.iconButtonSize)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("保存") {
                    let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    TailscaleAPIConfig.save(tailnet: tailnet,
                                            apiKey: key.isEmpty ? nil : key)
                    dismiss()
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(keyIssue != nil)
                .padding(.horizontal, PulseLayout.page)
                .padding(.vertical, 8)
                .background(NexusPalette.pageBackground)
            }
        }
    }
}
