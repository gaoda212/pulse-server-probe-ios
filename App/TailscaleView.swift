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
// 设置页已无填写入口（只读已存配置作备选源），save/clear 死代码已删。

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
            return "还没配置 Tailscale API Key。"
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
        HomeNetwork.tailscaleURLs[0],
        HomeNetwork.tailscaleURLs[1],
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
    /// 配置指纹（tailnet + 是否有 Key）：设置页改完回来据此决定要不要重拉 API。
    @State private var loadedConfigFingerprint = ""
    @State private var lastAPIAttempt: Date?
    @State private var offlineExpanded = false

    private var configFingerprint: String {
        "\(TailscaleAPIConfig.tailnet)|\(TailscaleAPIConfig.isConfigured)"
    }

    /// Agent 来源：本站设备优先，其次全部设备，任一带 tailscale 的即可。
    private var agentSource: (serverName: String, status: TailscaleStatus)? {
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
                    overview(status, sourceText: agent.map { "\($0.serverName) 上报" }
                        ?? (defaultStatus != nil ? "nanopi-r2s 上报" : "Tailscale API"))
                    peerSections(status)
                    if status.source == "api" {
                        Text("当前为 API 备选数据：没有直连地址与流量，延迟为到最近 DERP 区域的参考值。")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    emptyState
                }
                if let apiError, agent == nil {
                    Label(apiError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(NexusPalette.statusOrange)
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
        .refreshable { await refreshAll() }
        .task {
            await loadDefaultIfNeeded()
            await loadAPIIfNeeded()
        }
        .onChange(of: store.metrics) { _ in
            Task { await loadAPIIfNeeded() }
        }
        .onAppear {
            // 配置指纹变了（旧版存的 Key/tailnet 被清等）时补拉。
            if !loadedConfigFingerprint.isEmpty,
               loadedConfigFingerprint != configFingerprint {
                Task { await loadAPIIfNeeded(force: true) }
            }
        }
    }

    // MARK: 总览

    private func overview(_ status: TailscaleStatus, sourceText: String) -> some View {
        // 五个数一遍扫完，不走模型上五个各自 reduce 的计算属性。
        var online = status.selfPeer?.online == true ? 1 : 0
        var direct = 0, relayed = 0
        var exitNodes = status.selfPeer?.exitNode == true ? 1 : 0
        for peer in status.peers {
            if peer.online { online += 1 }
            if peer.isDirect { direct += 1 }
            if peer.isRelayed { relayed += 1 }
            if peer.exitNode { exitNodes += 1 }
        }
        let total = status.totalCount
        let offline = max(total - online, 0)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("tailnet").font(.title3.bold())
                    Text("数据来源：\(sourceText)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                StatusPill(online: online > 0).equatable()
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(online)")
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("/ \(total) 台在线")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if loadingDefault || loadingAPI { ProgressView() }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 8) {
                MetricTile("直连", "\(direct) 台").equatable()
                MetricTile("DERP 中继", "\(relayed) 台").equatable()
                MetricTile("离线", "\(offline) 台").equatable()
                MetricTile("出口节点", "\(exitNodes) 台").equatable()
            }
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }

    // MARK: 设备分组（本机 / 在线 / 离线）

    @ViewBuilder
    private func peerSections(_ status: TailscaleStatus) -> some View {
        let peers = sortedPeers(status)
        let selfPeers = peers.filter(\.isSelf)
        let onlinePeers = peers.filter { !$0.isSelf && $0.online }
        let offlinePeers = peers.filter { !$0.isSelf && !$0.online }
        peerGroup("本机", selfPeers)
        peerGroup("在线设备", onlinePeers)
        if !offlinePeers.isEmpty {
            DisclosureGroup(isExpanded: $offlineExpanded) {
                VStack(spacing: 0) {
                    ForEach(Array(offlinePeers.enumerated()),
                            id: \.element.id) { index, peer in
                        if index > 0 { Divider().padding(.leading, 50) }
                        TailscalePeerRow(peer: peer)
                    }
                }
                .padding(.top, 4)
            } label: {
                HStack(spacing: 8) {
                    Text("离线设备").font(.headline).foregroundStyle(.primary)
                    Spacer()
                    Text("\(offlinePeers.count) 台")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                .contentShape(Rectangle())
            }
            .padding(.horizontal, PulseLayout.cardPadding)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainCard()
        }
    }

    /// 一组一张卡、行间分隔线：旧版每台一张卡，设备多时
    /// 卡片边框满屏且滚动要画几十个圆角描边。
    @ViewBuilder
    private func peerGroup(_ title: String, _ peers: [TailscalePeer]) -> some View {
        if !peers.isEmpty {
            SectionHeader(title: title, trailing: "\(peers.count) 台")
            VStack(spacing: 0) {
                ForEach(Array(peers.enumerated()), id: \.element.id) { index, peer in
                    if index > 0 { Divider().padding(.leading, 50) }
                    TailscalePeerRow(peer: peer)
                }
            }
            .padding(.horizontal, PulseLayout.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainCard()
        }
    }

    /// 本机置顶，其次在线优先、活跃优先，最后按名称。
    private func sortedPeers(_ status: TailscaleStatus) -> [TailscalePeer] {
        var seen = Set<String>()
        let unique = status.allPeers.filter { seen.insert($0.id).inserted }
        return unique.sorted { a, b in
            if a.isSelf != b.isSelf { return a.isSelf }
            if a.online != b.online { return a.online }
            if a.active != b.active { return a.active }
            return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
        }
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

    @MainActor
    private func loadAPIIfNeeded(force: Bool = false) async {
        guard agentSource == nil, defaultStatus == nil,
              TailscaleAPIConfig.isConfigured, !loadingAPI else { return }
        if !force && apiStatus != nil && loadedConfigFingerprint == configFingerprint { return }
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

/// 不做 Equatable：本机/在线图标跟强调色（Environment），换色必须重绘。
struct TailscalePeerRow: View {
    @Environment(\.nexusTheme) private var theme
    let peer: TailscalePeer

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private var osIcon: String {
        let os = peer.os.lowercased()
        if os.contains("ios") || os.contains("iphone") || os.contains("ipad") {
            return "iphone"
        }
        if os.contains("mac") || os.contains("darwin") { return "laptopcomputer" }
        if os.contains("android") { return "smartphone" }
        if os.contains("windows") { return "desktopcomputer" }
        if os.contains("linux") { return "server.rack" }
        if os.contains("tv") { return "appletv" }
        return "desktopcomputer"
    }

    private var connectionColor: Color {
        // 离线优先于本机：本机离线不能被强调色掩盖成正常。
        if !peer.online { return NexusPalette.statusRed }
        if peer.isSelf { return theme.accent }
        if peer.isDirect { return NexusPalette.statusGreen }
        if peer.isRelayed { return NexusPalette.statusOrange }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                IconBadge(systemImage: osIcon,
                          color: peer.online ? nil : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(peer.displayName).font(.headline).lineLimit(1)
                        if peer.exitNode { BadgePill(title: "出口节点", color: NexusPalette.statusOrange) }
                    }
                    Text(subtitle)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(peer.connectionText)
                        .font(.caption.bold()).foregroundStyle(connectionColor)
                        .lineLimit(1)
                    if let latency = peer.latencyMs, peer.online, !peer.isSelf {
                        Text("\(Int(latency.rounded())) ms")
                            .font(.caption.bold()).monospacedDigit()
                            .foregroundStyle(latency < 50 ? NexusPalette.statusGreen
                                             : latency < 150 ? NexusPalette.statusOrange : NexusPalette.statusRed)
                    }
                }
            }
            if hasDetail {
                Divider()
                HStack(spacing: 14) {
                    if peer.rxBytes != nil || peer.txBytes != nil {
                        Label(bytes(peer.rxBytes), systemImage: "arrow.down")
                        Label(bytes(peer.txBytes), systemImage: "arrow.up")
                    }
                    if !peer.curAddr.isEmpty {
                        Label(peer.curAddr, systemImage: "link").lineLimit(1)
                    } else if peer.relay.isEmpty && !peer.preferredDERP.isEmpty && peer.online {
                        Label("DERP \(peer.preferredDERP)",
                              systemImage: "antenna.radiowaves.left.and.right")
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !peer.online, let lastSeen = peer.lastSeen {
                        Text("最后在线 \(Self.relativeFormatter.localizedString(for: lastSeen, relativeTo: Date()))")
                            .lineLimit(1)
                    } else if peer.active && !peer.isSelf {
                        Text("活跃连接").foregroundStyle(NexusPalette.statusGreen)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(peer.online || peer.isSelf ? 1 : 0.72)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(peer.displayName)，\(peer.online ? "在线" : "离线")，\(peer.connectionText)")
    }

    private var subtitle: String {
        var parts: [String] = []
        if !peer.ips.isEmpty { parts.append(peer.ips.joined(separator: " · ")) }
        if !peer.os.isEmpty { parts.append(peer.os) }
        if parts.isEmpty, !peer.dnsName.isEmpty, peer.dnsName != peer.displayName {
            parts.append(peer.dnsName)
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var hasDetail: Bool {
        peer.rxBytes != nil || peer.txBytes != nil || !peer.curAddr.isEmpty
            || (!peer.relay.isEmpty)
            || (peer.relay.isEmpty && !peer.preferredDERP.isEmpty && peer.online)
            || (!peer.online && peer.lastSeen != nil)
            || (peer.active && !peer.isSelf)
    }

}
