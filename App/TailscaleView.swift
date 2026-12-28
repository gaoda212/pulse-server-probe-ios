import SwiftUI

// MARK: - Tailscale 监控
//
// 数据来源，Agent 优先、默认接好不用填：
// 1. 任一已添加设备的 Agent 在 metrics JSON 里上报 tailscale 字段
//    （self/peers，见 MetricsParser.parseTailscale），有延迟/直连/DERP/流量，最全。
// 2. 默认源：直连 nanopi-r2s Agent 的 /tailscale 只读端点
//    （局域网 192.168.5.10 / tailnet 100.94.109.120，Agent 侧
//    带内置 Token），没添加设备也直接有数据。

/// 默认源：nanopi-r2s Agent /tailscale，局域网优先、tailnet 兜底。
/// 不用用户填地址/token/API，打开页面就拉。
enum DefaultTailscaleAgentClient {
    static let endpoints = [
        HomeNetwork.tailscaleURLs[0],
        HomeNetwork.tailscaleURLs[1],
    ]

    nonisolated static func fetchStatus(
        token: String = HomeNetwork.r2sAgentToken
    ) async -> TailscaleStatus? {
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 4
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            // 与 R2S 页同口径带 Token：只靠私网免密时来源
            // 网段不在白名单就 401，页面永远没数据。
            if !token.isEmpty {
                request.setValue("Bearer \(token)",
                                 forHTTPHeaderField: "Authorization")
                request.setValue(token, forHTTPHeaderField: "X-API-Key")
            }
            guard let (data, response) = try? await BoundedHTTP.shared.fetch(
                    request, limit: 2 * 1024 * 1024),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  JSONGuard.isSafe(data),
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
    @State private var defaultStatus: TailscaleStatus?
    @State private var loadingDefault = false
    @State private var offlineExpanded = false

    /// Agent 来源：任一已添加设备带 tailscale 上报即可。
    private var agentSource: (serverName: String, status: TailscaleStatus)? {
        for server in store.servers {
            if let status = store.metrics[server.id]?.tailscale, !status.isEmpty {
                return (server.name, status)
            }
        }
        return nil
    }

    var body: some View {
        let agent = agentSource
        let status = agent?.status ?? defaultStatus
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                if let status, !status.isEmpty {
                    overview(status, sourceText: agent.map { "\($0.serverName) 上报" }
                        ?? "nanopi-r2s 上报")
                    peerSections(status)
                } else {
                    emptyState
                }
            }
            .padding(PulseLayout.page)
        }
        .pulsePage()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refreshAll() }
        .task { await loadDefaultIfNeeded() }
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
        return VStack(alignment: .leading, spacing: PulseLayout.cardSpacing) {
            BrandHeader(
                title: "tailnet",
                statusText: online > 0 ? "运行中" : "未连接",
                statusColor: online > 0
                    ? NexusPalette.statusGreen : NexusPalette.statusRed,
                subtitle: "数据来源：\(sourceText)",
                trailing: "\(online)/\(total) 台在线")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 12) {
                StatCard(icon: "checkmark.circle.fill",
                         iconColor: .green, title: "在线",
                         value: "\(online)", unit: "台",
                         subtitle: "共 \(total) 台")
                StatCard(icon: "bolt.horizontal.circle.fill",
                         iconColor: .green, title: "直连",
                         value: "\(direct)", unit: "台")
                StatCard(icon: "arrow.triangle.branch",
                         iconColor: .orange, title: "DERP 中继",
                         value: "\(relayed)", unit: "台")
                StatCard(icon: "moon.zzz.fill",
                         iconColor: .gray, title: "离线",
                         value: "\(offline)", unit: "台")
                StatCard(icon: "globe",
                         iconColor: .teal, title: "出口节点",
                         value: "\(exitNodes)", unit: "台")
                StatCard(icon: "server.rack",
                         iconColor: .blue, title: "总设备",
                         value: "\(total)", unit: "台")
            }
            PanelCard(spacing: 12) {
                HStack {
                    Text("在线占比")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("直连 \(direct) · 中继 \(relayed)")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                RankingBar(label: "在线设备",
                           valueText: "\(online)/\(total)",
                           ratio: total > 0
                               ? Double(online) / Double(total) : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                        if index > 0 { Divider().padding(.leading, 36) }
                        TailscalePeerRow(peer: peer)
                    }
                }
                .padding(.top, 4)
            } label: {
                HStack(spacing: 8) {
                    Text("离线设备").font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                    Spacer()
                    Text("\(offlinePeers.count) 台")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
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
                    if index > 0 { Divider().padding(.leading, 36) }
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
        }
    }

    @MainActor
    private func refreshAll() async {
        await store.refresh()
        await loadDefaultIfNeeded(force: true)
    }

    @MainActor
    private func loadDefaultIfNeeded(force: Bool = false) async {
        guard agentSource == nil, !loadingDefault else { return }
        if !force && defaultStatus != nil { return }
        loadingDefault = true
        defer { loadingDefault = false }
        // 用 R2S 设备当前 Token（编辑页改过就跟随），没有才内置。
        let token = store.servers.first {
            HomeNetwork.isR2S(host: $0.host, url: $0.url, name: $0.name)
        }?.token ?? HomeNetwork.r2sAgentToken
        if let status = await DefaultTailscaleAgentClient
            .fetchStatus(token: token) {
            defaultStatus = status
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
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                IconBadge(systemImage: osIcon,
                          color: peer.online ? nil : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(peer.displayName).font(.system(size: 17)).lineLimit(1).minimumScaleFactor(0.8)
                        if peer.exitNode { BadgePill(title: "出口节点", color: NexusPalette.statusOrange) }
                    }
                    Text(subtitle)
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(peer.connectionText)
                        .font(.system(size: 13)).foregroundStyle(connectionColor)
                        .lineLimit(1)
                    if let latency = peer.latencyMs, peer.online, !peer.isSelf {
                        Text("\(safeInt(latency)) ms")
                            .font(.system(size: 13))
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
                    }
                    Spacer(minLength: 0)
                    if !peer.online, let lastSeen = peer.lastSeen {
                        Text("最后在线 \(Self.relativeFormatter.localizedString(for: lastSeen, relativeTo: Date()))")
                            .lineLimit(1)
                    } else if peer.active && !peer.isSelf {
                        Text("活跃连接").foregroundStyle(NexusPalette.statusGreen)
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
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
            || !peer.relay.isEmpty
            || (!peer.online && peer.lastSeen != nil)
            || (peer.active && !peer.isSelf)
    }

}
