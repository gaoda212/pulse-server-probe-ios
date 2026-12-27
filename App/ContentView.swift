import SwiftUI
import Charts
import UIKit
import UserNotifications

/// 本地主题：强调色 + 深浅色，设置页「外观」可换。
enum PulseTheme: String, CaseIterable, Identifiable {
    case nexus = "靛蓝青", emerald = "翡翠绿", ocean = "海洋蓝", violet = "紫罗兰", sunset = "落日橙", rose = "樱花粉", graphite = "石墨灰"
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .nexus: return NexusPalette.cyan
        case .emerald: return .green; case .ocean: return .blue; case .violet: return .purple
        case .sunset: return .orange; case .rose: return .pink; case .graphite: return .gray
        }
    }
}
enum PulseAppearance: String, CaseIterable, Identifiable {
    case system = "跟随系统", light = "浅色", dark = "深色"
    var id: String { rawValue }
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}
enum ServerViewMode: String, CaseIterable, Identifiable {
    case card = "卡片", grid = "网格", table = "表格"
    var id: String { rawValue }
    var icon: String { self == .card ? "rectangle.stack" : self == .grid ? "square.grid.2x2" : "tablecells" }
}

func expiryText(_ s: ServerNode) -> String? {
    guard let days = s.daysToExpiry else { return nil }
    if days < 0 { return "已过期 \(abs(days)) 天" }
    if days == 0 { return "今天到期" }
    return "\(days) 天后到期"
}

// MARK: - 指标首页派生数据（一次算完，body 内不再反复过滤/排序/扫历史）

struct NetworkPoint: Identifiable {
    let date: Date
    let inRate: Double
    let outRate: Double
    var id: Date { date }
}

struct HomeModel {
    var list: [ServerNode] = []
    var groups: [ServerGroup] = []
    var groupNames: [String] = []
    var onlineCount = 0
    var knownCount = 0
    var avgCPU: Double?
    var avgMemory: Double?
    var avgDisk: Double?
    var totalIn = 0.0
    var totalOut = 0.0
    var trafficTotal: Double?
    var avgLatency: Double?
    var alertCount = 0
    var expiringCount = 0
    var networkPoints: [NetworkPoint] = []

    // 共享快照缓存：overview（空查询/全部分组）与 serverList（搜索/
    // 分组筛选）各一份、按 key 并存，一轮刷新里两 Tab 先后求值互不
    // 驱逐；同 key 且 store.dataVersion 没变就直接返回上次结果，
    // 不再重复过滤/排序/扫历史算告警数与网络曲线。
    // networkPoints 是近 1 小时时间窗、expiringCount 随日期变，
    // 数据没变时最多复用 60 秒，过期重算。
    private struct CacheKey: Hashable {
        let storeID: ObjectIdentifier
        let query: String
        let groupFilter: String
        let sort: String
    }
    private struct CacheEntry {
        let version: Int
        let computedAt: Date
        let model: HomeModel
    }
    @MainActor private static var cache: [CacheKey: CacheEntry] = [:]

    @MainActor
    static func make(store: ServerStore, query: String, groupFilter: String,
                     sort: ServerSort) -> HomeModel {
        let now = Date()
        let key = CacheKey(storeID: ObjectIdentifier(store), query: query,
                           groupFilter: groupFilter, sort: sort.rawValue)
        if let entry = cache[key], entry.version == store.dataVersion,
           now.timeIntervalSince(entry.computedAt) < 60 {
            return entry.model
        }
        var model = HomeModel()
        let siteServers = store.siteServers
        model.groupNames = ServerGrouping.groups(siteServers).map(\.name)

        let filtered = siteServers.filter { server in
            let group = server.group.trimmingCharacters(in: .whitespaces).isEmpty
                ? "默认" : server.group
            guard groupFilter == "全部" || group == groupFilter else { return false }
            if query.isEmpty { return true }
            if ServerSearch.matches(server, query: query) { return true }
            let m = store.metrics[server.id]
            return m?.os.localizedCaseInsensitiveContains(query) == true
                || m?.cpuModel.localizedCaseInsensitiveContains(query) == true
        }
        model.list = sort.sorted(filtered, metrics: store.metrics)
        model.groups = ServerGrouping.groups(model.list)

        let online = siteServers.compactMap { store.metrics[$0.id] }.filter(\.online)
        model.onlineCount = online.count
        model.knownCount = siteServers.filter { store.metrics[$0.id] != nil }.count
        func avg(_ key: KeyPath<Metrics, Double?>) -> Double? {
            let values = online.compactMap { $0[keyPath: key] }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        model.avgCPU = avg(\.cpu)
        model.avgMemory = avg(\.memory)
        model.avgDisk = avg(\.disk)
        model.totalIn = online.compactMap(\.netIn).reduce(0, +)
        model.totalOut = online.compactMap(\.netOut).reduce(0, +)
        let traffic = online.compactMap(\.trafficTotal)
        model.trafficTotal = traffic.isEmpty ? nil : traffic.reduce(0, +)
        model.avgLatency = avg(\.latencyMs)
        // 告警数与告警页同口径（离线/阈值/流量，含本账期用量），只算本站。
        model.alertCount = siteServers.filter { server in
            guard let metrics = store.metrics[server.id] else { return false }
            // 没设流量配额就不扫历史算用量，设备列表渲染不背这个成本。
            let usageGB: Double? = server.trafficQuotaGB > 0
                ? TrafficQuota.cycleUsage(
                    currentTotal: metrics.trafficTotal,
                    history: store.history[server.id] ?? [],
                    resetDay: server.trafficResetDay).map { $0 / 1073741824 }
                : nil
            return !AlertEngine.messages(server: server, metrics: metrics,
                                         trafficUsageGB: usageGB).isEmpty
        }.count
        model.expiringCount = siteServers.filter {
            guard let days = $0.daysToExpiry else { return false }
            return days >= 0 && days <= $0.expiryRemindDays
        }.count
        model.networkPoints = networkPoints(store: store, servers: siteServers)
        // 搜索词防抖后逐个都会产生新 key，缓存封顶防无限涨：满 8 份
        // 且是新 key 就整表清掉，overview/serverList 随即重算回填。
        if cache.count >= 8, cache[key] == nil { cache.removeAll() }
        cache[key] = CacheEntry(version: store.dataVersion, computedAt: now,
                                model: model)
        return model
    }

    /// 全站近 1 小时网络曲线：每台同一分钟先取平均再跨台求和（直接相加会按
    /// 刷新频率放大）；只从历史尾部往前扫到 1 小时前为止，不扫 30 天全量；
    /// 最后抽稀到至多 60 个点，Chart 绘制成本恒定。
    @MainActor
    private static func networkPoints(store: ServerStore, servers: [ServerNode]) -> [NetworkPoint] {
        let cutoff = Date().addingTimeInterval(-3600)
        var perMinute: [Date: [UUID: (inSum: Double, outSum: Double, count: Double)]] = [:]
        for server in servers {
            for point in (store.history[server.id] ?? []).reversed() {
                if point.date < cutoff { break }
                let minute = Date(timeIntervalSince1970:
                    (point.date.timeIntervalSince1970 / 60).rounded(.down) * 60)
                var bucket = perMinute[minute]?[server.id] ?? (0, 0, 0)
                bucket.inSum += point.netIn
                bucket.outSum += point.netOut
                bucket.count += 1
                perMinute[minute, default: [:]][server.id] = bucket
            }
        }
        let sorted = perMinute.map { minute, byServer in
            NetworkPoint(
                date: minute,
                inRate: byServer.values.reduce(0) { $0 + $1.inSum / max($1.count, 1) },
                outRate: byServer.values.reduce(0) { $0 + $1.outSum / max($1.count, 1) })
        }.sorted { $0.date < $1.date }
        guard sorted.count > 60 else { return sorted }
        let step = Double(sorted.count - 1) / 59.0
        return (0..<60).map { sorted[Int((Double($0) * step).rounded())] }
    }
}

/// 设置入口（齿轮）：各 Tab 工具栏共用，设置全 Tab 可达。
/// 入口名「设置」= SettingsView 的 navigationTitle。
/// 目的地靠环境里的 ServerStore，各 Tab 都已注入。
struct SettingsGearLink: View {
    var body: some View {
        NavigationLink { SettingsView() } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: PulseLayout.iconButtonSize,
                       height: PulseLayout.iconButtonSize)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("设置")
    }
}

// MARK: - 根视图：家庭网络中控，底部药丸 总览 / Surge / AI / 设备 / 告警；设置各 Tab 工具栏齿轮可达

struct ContentView: View {
    @EnvironmentObject var store: ServerStore
    @State private var editing: ServerNode?
    @State private var adding = false
    @State private var query = ""
    @State private var debouncedQuery = ""
    @State private var deleting: ServerNode?
    @State private var groupFilter = "全部"
    @State private var visibleLimit = 30
    @AppStorage("serverSort") private var sortRaw = ServerSort.name.rawValue
    @AppStorage("serverViewMode") private var viewModeRaw = ServerViewMode.card.rawValue
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.nexus.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue
    @State private var tab: PulseTab = .overview
    @AppStorage("nexusStyleV2") private var nexusStyleApplied = false
    @State private var keyboardVisible = false
    /// Surge 中控状态（另一块新建 SurgeMCPStore / SurgeControlView / AIControlView）：
    /// 同一份注入 Surge 页、AI 页，总览顶部也读它的 status。
    @StateObject private var surgeStore = SurgeMCPStore()

    var viewMode: ServerViewMode { ServerViewMode(rawValue: viewModeRaw) ?? .card }
    var sort: ServerSort { ServerSort(rawValue: sortRaw) ?? .name }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { overview }
                .environmentObject(surgeStore)
                .tag(PulseTab.overview)
            NavigationStack { SurgeControlView(store: surgeStore) }
                .environmentObject(store)
                .environmentObject(surgeStore)
                .tag(PulseTab.surge)
            NavigationStack {
                AIControlView()
                    // AI 页 trailing 已有清空 + AI 接口设置两个图标，
                    // 设置齿轮放 leading 不挤（不改 AIControlView 本身，
                    // toolbar 与其内部 toolbar 按 placement 合并）。
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            SettingsGearLink()
                        }
                    }
            }
            .environmentObject(store)
            .environmentObject(surgeStore)
            .tag(PulseTab.ai)
            NavigationStack { serverList }.tag(PulseTab.devices)
            NavigationStack { AlertsView() }.tag(PulseTab.alerts)
        }
        // 环境光注入：所有卡片点阵/辉光随当前 Tab 主题色。
        .environment(\.nexusAmbient, tab.ambientColor)
        // 系统底栏隐藏，改悬浮液态玻璃药丸（同 Orbit 口径）。
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if !keyboardVisible {
                PulsePillTabBar(selection: $tab)
                    // iPad 上不整宽拉伸，药丸保持手机口径宽度居中。
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
                    // 真机反馈药丸偏高：safeAreaInset 把它顶在
                    // 安全区上方（15 Pro Max 底部安全区 34pt，
                    // 药丸底边离屏底约 38pt）。视觉下移 16pt
                    // 探入 Home 指示条区，像系统悬浮底栏；布局
                    // 占位不变，页面底部留白不受影响。
                    .offset(y: 16)
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .fullScreenCover(isPresented: $adding) {
            EditView(server: newServer(), isNew: true) {
                store.servers.append($0)
                store.scheduleExpiryReminders()
                store.requestNotificationAuthorization()
                Task { await store.refresh() }
            }
        }
        .fullScreenCover(item: $editing) { server in
            EditView(server: server, isNew: false) { value in
                if let i = store.servers.firstIndex(where: { $0.id == value.id }) {
                    store.servers[i] = value
                }
                store.scheduleExpiryReminders()
            }
        }
        .tint((PulseTheme(rawValue: themeRaw) ?? .nexus).color)
        .preferredColorScheme((PulseAppearance(rawValue: appearanceRaw) ?? .system).scheme)
        .task {
            if !nexusStyleApplied {
                themeRaw = PulseTheme.nexus.rawValue
                appearanceRaw = PulseAppearance.system.rawValue
                nexusStyleApplied = true
            }
            await store.refresh()
            if surgeStore.isConfigured, surgeStore.status == nil {
                await surgeStore.refresh()
            }
        }
    }

    func newServer() -> ServerNode {
        var server = ServerNode(name: "新设备")
        server.siteID = store.currentSite?.id
        return server
    }

    // MARK: 设备列表（原服务器列表，数据展示不变）

    var serverList: some View {
        // 派生数据整页只算一次；搜索已防抖、列表分页截断，滑动只画可见行。
        let model = HomeModel.make(store: store, query: debouncedQuery,
                                   groupFilter: groupFilter, sort: sort)
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                sitePicker
                    .padding(.horizontal, PulseLayout.cardPadding)
                    .padding(.vertical, 4)
                    .plainCard()
                if !model.groupNames.isEmpty { groupChips(model) }
                serverSection(model)
                if model.list.count > visibleLimit {
                    Button("显示更多（已显示 \(visibleLimit) / \(model.list.count) 台）") {
                        visibleLimit += 30
                    }
                    .buttonStyle(PulseSecondaryButtonStyle())
                }
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("设备")
        .searchable(text: $query, prompt: "搜索设备")
        .task(id: query) {
            // 搜索防抖 250ms：逐字输入不再逐字全表过滤排序。
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { debouncedQuery = query }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                PulseIconButton(systemImage: "arrow.clockwise", label: "刷新") {
                    Task { await store.refresh() }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("视图", selection: $viewModeRaw) {
                        ForEach(ServerViewMode.allCases) {
                            Label($0.rawValue, systemImage: $0.icon).tag($0.rawValue)
                        }
                    }
                    Picker("排序", selection: $sortRaw) {
                        ForEach(ServerSort.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                } label: {
                    Image(systemName: viewMode.icon)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: PulseLayout.iconButtonSize,
                               height: PulseLayout.iconButtonSize)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("视图与排序")
                PulseIconButton(systemImage: "plus", label: "添加设备") { adding = true }
                SettingsGearLink()
            }
        }
        .confirmationDialog("删除这台设备？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("删除 \(deleting?.name ?? "")", role: .destructive) {
                if let deleting { store.deleteServer(deleting) }
                deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            Text("历史曲线和到期提醒会一起删掉，不能恢复。")
        }
        .refreshable { await store.refresh() }
        .onChange(of: debouncedQuery) { _ in visibleLimit = 30 }
        .onChange(of: groupFilter) { _ in visibleLimit = 30 }
        .onChange(of: sortRaw) { _ in visibleLimit = 30 }
        .onChange(of: viewModeRaw) { _ in visibleLimit = 30 }
        .onChange(of: store.currentSiteID) { _ in visibleLimit = 30; groupFilter = "全部" }
        .onChange(of: model.groupNames) { names in
            // 分组被改名/删除后筛选还停在旧分组，列表会空着且芯片也选不回来。
            if groupFilter != "全部" && !names.contains(groupFilter) { groupFilter = "全部" }
        }
    }

    // MARK: 总览（汇总三环 + 网络曲线 + 流量入口，只看数据）

    /// Tailscale 入口副标题：有 Agent 上报就显示在线数，没有就说明能看什么。
    var tailscaleSubtitle: String {
        for server in store.siteServers + store.servers {
            if let status = store.metrics[server.id]?.tailscale, !status.isEmpty {
                return "\(status.onlineCount)/\(status.totalCount) 台在线 · 直连与 DERP 状态"
            }
        }
        return "设备在线、直连与 DERP 状态"
    }

    var overview: some View {
        let model = HomeModel.make(store: store, query: "",
                                   groupFilter: "全部", sort: sort)
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                homeNetworkCard(model)
                // 一级入口行（入口名 = 目的地页标题）：Tailscale / 流量。
                VStack(spacing: 0) {
                    NavigationLink { TailscaleView() } label: {
                        MenuRow(title: "Tailscale",
                                subtitle: tailscaleSubtitle,
                                systemImage: "point.3.connected.trianglepath.dotted",
                                tint: NexusPalette.indigo)
                    }
                    .buttonStyle(.plain)
                    Divider()
                    NavigationLink { TrafficView() } label: {
                        MenuRow(title: "流量",
                                subtitle: "本站累计与每台配额",
                                systemImage: "chart.bar", tint: .teal)
                    }
                    .buttonStyle(.plain)
                    Divider()
                    NavigationLink { MCPCommandsView() } label: {
                        MenuRow(title: "MCP 服务器",
                                subtitle: "全部 \(MCPCommandCatalog.all.count) 个命令，点选执行",
                                systemImage: "terminal", tint: NexusPalette.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()
                summary(model)
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("总览")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                PulseIconButton(systemImage: "arrow.clockwise", label: "刷新") {
                    Task { await store.refresh() }
                }
            }
            // 设置入口固定在右上角齿轮（各 Tab 同位置/同入口）。
            ToolbarItem(placement: .topBarTrailing) {
                SettingsGearLink()
            }
        }
        .refreshable { await store.refresh() }
    }

    @ViewBuilder
    func serverSection(_ model: HomeModel) -> some View {
        if store.siteServers.isEmpty {
            EmptyStateCard(
                systemImage: "server.rack",
                title: "本站还没有设备",
                message: "只用自己的连接：自建 Agent、HTTP 探活、TCP 探活。",
                actionTitle: "添加设备") { adding = true }
        } else if model.list.isEmpty {
            EmptyStateCard(
                systemImage: "magnifyingglass",
                title: debouncedQuery.isEmpty ? "「\(groupFilter)」分组里没有设备"
                    : "没搜到「\(debouncedQuery)」",
                message: "可按名称、主机、分组、地区、标签、URL、类型搜，多个词用空格分开。",
                actionTitle: "清除筛选") { query = ""; debouncedQuery = ""; groupFilter = "全部" }
        } else if viewMode == .grid {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Array(model.list.prefix(visibleLimit))) { serverRow($0, compact: true) }
            }
        } else if viewMode == .table {
            tableHeader
            ForEach(Array(model.list.prefix(visibleLimit))) { tableRow($0) }
        } else if sort == .name && groupFilter == "全部" && model.groups.count > 1 {
            ForEach(displayedGroups(model)) { group in
                SectionHeader(title: group.name, trailing: "\(group.servers.count) 台")
                ForEach(group.servers) { serverRow($0) }
            }
        } else {
            ForEach(Array(model.list.prefix(visibleLimit))) { serverRow($0) }
        }
    }

    /// 分组模式下同样分页：按组顺序截断到 visibleLimit 台。
    func displayedGroups(_ model: HomeModel) -> [ServerGroup] {
        var remaining = visibleLimit
        var result: [ServerGroup] = []
        for group in model.groups where remaining > 0 {
            let shown = Array(group.servers.prefix(remaining))
            remaining -= shown.count
            result.append(ServerGroup(name: group.name, servers: shown))
        }
        return result
    }

    func groupChips(_ model: HomeModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(["全部"] + model.groupNames, id: \.self) { name in
                    PulseChip(title: name, selected: groupFilter == name) {
                        groupFilter = name
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    var tableHeader: some View {
        HStack(spacing: 8) {
            Text("设备").frame(maxWidth: .infinity, alignment: .leading)
            Text("CPU").frame(width: 48)
            Text("内存").frame(width: 48)
            Text("下行").frame(width: 86)
            Text("到期").frame(width: 62)
        }
        .font(.caption.bold()).foregroundStyle(.secondary)
        .padding(.horizontal, PulseLayout.cardPadding)
    }

    func tableRow(_ server: ServerNode) -> some View {
        let metrics = store.metrics[server.id]
        return NavigationLink { DetailView(server: server) } label: {
            HStack(spacing: 8) {
                Circle().fill(metrics == nil ? Color.gray
                              : metrics?.online == true ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name).bold().lineLimit(1)
                    Text([server.region, server.group].filter { !$0.isEmpty }
                        .joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(pct(metrics?.cpu)).frame(width: 48).monospacedDigit()
                Text(pct(metrics?.memory)).frame(width: 48).monospacedDigit()
                Text(rate(metrics?.netIn)).frame(width: 86).lineLimit(1).monospacedDigit()
                Text(expiryText(server) ?? "—").frame(width: 62).lineLimit(1)
            }
            .font(.caption)
            .frame(minHeight: PulseLayout.menuRowHeight)
            .padding(.horizontal, PulseLayout.cardPadding)
            .plainCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { serverMenu(server) }
    }

    func serverRow(_ server: ServerNode, compact: Bool = false) -> some View {
        NavigationLink { DetailView(server: server) } label: {
            ServerCard(server: server, metrics: store.metrics[server.id], compact: compact)
                .equatable()
        }
        .buttonStyle(.plain)
        .contextMenu { serverMenu(server) }
    }

    @ViewBuilder
    func serverMenu(_ server: ServerNode) -> some View {
        Button("编辑设备") { editing = server }
        Button("复制设备") { store.duplicateServer(server) }
        Button("删除设备", role: .destructive) { deleting = server }
    }

    /// 总览大卡（本页唯一玻璃层）：Nexus 品牌头 + 在线大数字 +
    /// 四项统计 + Surge 状态行 + 四个快捷入口，一屏管全家。
    func homeNetworkCard(_ model: HomeModel) -> some View {
        let surgeStatus: String = {
            guard let status = surgeStore.status else {
                return surgeStore.isConfigured
                    ? (surgeStore.lastError ?? "已配置，正在连接…") : ""
            }
            var parts: [String] = []
            if let profile = status.profile, !profile.isEmpty { parts.append(profile) }
            if let mode = status.outboundMode?.title ?? status.mode, !mode.isEmpty {
                parts.append("\(mode)模式")
            }
            if let uptime = status.uptimeText { parts.append("已运行 \(uptime)") }
            return parts.isEmpty ? "已连接" : parts.joined(separator: " · ")
        }()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "v.square.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(NexusPalette.cyan)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Nexus 家庭网络").font(.headline)
                    Text(store.refreshing ? "刷新中…"
                         : store.siteServers.isEmpty ? "还没添加设备"
                         : "本站 \(store.siteServers.count) 台设备")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(online: model.onlineCount > 0).equatable()
            }
            if store.siteServers.isEmpty {
                Text("还没有设备数据。去「设备」页添加家里的服务器/NAS，或先去「Surge」页连接网关，这里就会显示在线数、流量和延迟。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(model.onlineCount)")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("/ \(store.siteServers.count) 台在线")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(model.avgLatency.map { "\(Int($0.rounded())) ms" } ?? "—")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("平均延迟").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    StatTile(title: "总流量", value: bytes(model.trafficTotal)).equatable()
                    StatTile(title: "下行", value: rate(model.totalIn)).equatable()
                    StatTile(title: "上行", value: rate(model.totalOut)).equatable()
                    StatTile(title: "告警", value: "\(model.alertCount) 台").equatable()
                }
            }
            Divider()
            Button { tab = .surge } label: {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NexusPalette.accent)
                        .frame(width: 36, height: 36)
                        .background(NexusPalette.accent.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Surge").foregroundStyle(.primary)
                        Text(surgeStatus.isEmpty ? "未连接，点这里去 Surge 页连接" : surgeStatus)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .frame(minHeight: PulseLayout.menuRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(surgeStatus.isEmpty ? "Surge 未连接，去连接" : "Surge \(surgeStatus)")
            HStack(spacing: 8) {
                quickAction(title: "Surge", icon: "bolt.shield.fill") { tab = .surge }
                quickAction(title: "AI", icon: "sparkles") { tab = .ai }
                quickAction(title: "设备", icon: "server.rack") { tab = .devices }
                quickAction(title: "告警", icon: "bell.badge.fill") { tab = .alerts }
            }
        }
        .padding(20)
        .heroGlass()
    }

    private func quickAction(title: String, icon: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(NexusPalette.cyan)
                Text(title).font(.caption.bold()).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(NexusPalette.inset,
                        in: RoundedRectangle(cornerRadius: PulseLayout.insetRadius))
            .contentShape(RoundedRectangle(cornerRadius: PulseLayout.insetRadius))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// NeoServer 式总览：所有设备 + 站点切换 + 三环 + Network/I/O 曲线。
    /// 这是本页唯一的玻璃功能层。
    func summary(_ model: HomeModel) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("所有设备").font(.title3.bold())
                    Text(store.refreshing ? "刷新中…"
                         : "\(model.onlineCount)/\(store.siteServers.count) 在线 · 每 \(Int(max(store.intervalSec, 3))) 秒刷新"
                           + (store.lastRefreshAt.map {
                               " · \($0.formatted(date: .omitted, time: .standard))"
                           } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(online: model.onlineCount > 0).equatable()
            }
            sitePicker
            HStack(spacing: 8) {
                RingGauge(title: "CPU", value: model.avgCPU, size: 84).equatable()
                RingGauge(title: "Memory", value: model.avgMemory, size: 84).equatable()
                RingGauge(title: "Disk", value: model.avgDisk, size: 84).equatable()
            }
            Divider()
            HStack(spacing: 12) {
                Text("Network / I/O").font(.subheadline.bold())
                Spacer()
                Label(rate(model.totalIn), systemImage: "arrow.down")
                Label(rate(model.totalOut), systemImage: "arrow.up")
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            networkChart(model.networkPoints)
            HStack(spacing: 8) {
                StatTile(title: "离线",
                         value: model.knownCount == 0 ? "—"
                            : "\(model.knownCount - model.onlineCount) 台").equatable()
                StatTile(title: "分组", value: "\(model.groupNames.count) 组").equatable()
                StatTile(title: "累计流量", value: bytes(model.trafficTotal)).equatable()
                StatTile(title: "即将到期", value: "\(model.expiringCount) 台").equatable()
            }
        }
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }

    var sitePicker: some View {
        HStack(spacing: 8) {
            Image(systemName: "building.2").foregroundStyle(.secondary)
            Picker("站点", selection: Binding(
                get: { store.currentSiteID ?? store.sites.first?.id ?? UUID() },
                set: { store.currentSiteID = $0; store.publishSnapshot() }
            )) {
                ForEach(store.sites) { site in Text(site.name).tag(site.id) }
            }
            .pickerStyle(.menu)
            Spacer()
            Text("\(store.sites.count) 个站点").font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: PulseLayout.iconButtonSize)
    }

    @ViewBuilder
    func networkChart(_ points: [NetworkPoint]) -> some View {
        if points.count < 2 {
            Text("刷新两次后显示 Network 曲线")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 72)
        } else {
            Chart(points) { point in
                LineMark(x: .value("时间", point.date),
                         y: .value("下行", point.inRate / 1048576))
                    .foregroundStyle(NexusPalette.cyan).interpolationMethod(.catmullRom)
                AreaMark(x: .value("时间", point.date),
                         y: .value("下行", point.inRate / 1048576))
                    .foregroundStyle(NexusPalette.cyan.opacity(0.16)).interpolationMethod(.catmullRom)
                LineMark(x: .value("时间", point.date),
                         y: .value("上行", point.outRate / 1048576))
                    .foregroundStyle(NexusPalette.indigo).interpolationMethod(.catmullRom)
            }
            .chartYAxisLabel("MB/s")
            .frame(height: 110)
        }
    }
}

// MARK: - 每台服务器卡（平涂、Equatable，值没变滑动时不重绘）

struct ServerCard: View, Equatable {
    let server: ServerNode
    let metrics: Metrics?
    var compact = false

    var subtitle: String {
        // URL 可能夹带 ?token=…，卡片副标题只显示剥掉凭据后的地址。
        let address = server.host.isEmpty
            ? ConfigBackup.stripURLCredentials(server.url) : server.host
        return [server.region, address, metrics?.os ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "server.rack")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NexusPalette.accent)
                    .frame(width: 36, height: 36)
                    .background(NexusPalette.accent.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name).font(.headline).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                StatusPill(online: metrics?.online == true).equatable()
            }
            if let text = expiryText(server), let days = server.daysToExpiry,
               days <= server.expiryRemindDays {
                Label(text, systemImage: "calendar.badge.exclamationmark")
                    .font(.caption2.bold()).foregroundStyle(days < 0 ? .red : .orange)
            }
            if let metrics, !metrics.online, !metrics.message.isEmpty {
                Label(metrics.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            HStack(spacing: compact ? 4 : 8) {
                // 网格半宽卡内宽约 130pt，三环必须小一号才不溢出裁切。
                RingGauge(title: "CPU", value: metrics?.cpu, size: compact ? 40 : 68).equatable()
                RingGauge(title: "Memory", value: metrics?.memory, size: compact ? 40 : 68)
                    .equatable()
                RingGauge(title: "Disk", value: metrics?.disk, size: compact ? 40 : 68).equatable()
            }
            Divider()
            HStack(spacing: 12) {
                Label(rate(metrics?.netIn), systemImage: "arrow.down")
                Label(rate(metrics?.netOut), systemImage: "arrow.up")
                Spacer()
                if let latency = metrics?.latencyMs {
                    Text("\(Int(latency)) ms")
                }
                if !compact {
                    Text("负载 \(metrics?.load1.map { String(format: "%.2f", $0) } ?? "—")")
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            if !compact {
                HStack(spacing: 12) {
                    Label(bytes(metrics?.trafficIn), systemImage: "arrow.down.circle")
                    Label(bytes(metrics?.trafficOut), systemImage: "arrow.up.circle")
                    Spacer()
                    if let price = server.priceText { Label(price, systemImage: "creditcard") }
                    Text("运行 \(formatUptime(metrics?.uptime))")
                }
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
        .contentShape(Rectangle())
    }
}

// MARK: - 服务器详情（全屏 push；头卡玻璃，其余平涂）

struct DetailView: View {
    @EnvironmentObject var store: ServerStore
    @State private var csvURL: URL?
    @State private var range: HistoryRange = .h1
    @State private var aggregation: ChartAggregation = .raw
    @State private var editing = false
    @State private var cachedHistory: [HistoryPoint] = []
    @State private var confirmingDelete = false
    @Environment(\.dismiss) private var dismiss
    let server: ServerNode

    var metrics: Metrics? { store.metrics[server.id] }
    var live: ServerNode { store.servers.first { $0.id == server.id } ?? server }

    var body: some View {
        // 历史聚合缓存：只在点数/范围/聚合变化时后台重算，
        // body 重绘（每轮刷新）不再主线程重聚合四图。
        let history = cachedHistory
        let pointCount = store.history[server.id]?.count ?? 0
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                header
                actions(pointCount: pointCount)
                rangePicker
                chartCard("CPU / 内存 / 磁盘 %", history: history) { points in
                    Chart(points) { point in
                        LineMark(x: .value("时间", point.date), y: .value("CPU", point.cpu))
                            .foregroundStyle(NexusPalette.cyan)
                        LineMark(x: .value("时间", point.date), y: .value("内存", point.memory))
                            .foregroundStyle(NexusPalette.indigo)
                        LineMark(x: .value("时间", point.date), y: .value("磁盘", point.disk))
                            .foregroundStyle(.orange)
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 180)
                    if let summary = HistoryStats.summary(points.map(\.cpu)) {
                        Text("CPU 最低 \(Int(summary.min))% · 平均 \(Int(summary.avg))% · P95 \(Int(summary.p95))% · 最高 \(Int(summary.max))%")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                chartCard("网络速率 MB/s", history: history) { points in
                    Chart(points) { point in
                        LineMark(x: .value("时间", point.date),
                                 y: .value("下行", point.netIn / 1048576))
                            .foregroundStyle(NexusPalette.cyan)
                        LineMark(x: .value("时间", point.date),
                                 y: .value("上行", point.netOut / 1048576))
                            .foregroundStyle(NexusPalette.indigo)
                    }
                    .frame(height: 140)
                    Text("青下行 · 靛蓝上行").font(.caption2).foregroundStyle(.secondary)
                }
                chartCard("延迟 ms", history: history) { points in
                    Chart(points) { point in
                        LineMark(x: .value("时间", point.date),
                                 y: .value("延迟", point.latencyMs))
                            .foregroundStyle(.purple)
                        AreaMark(x: .value("时间", point.date),
                                 y: .value("延迟", point.latencyMs))
                            .foregroundStyle(.purple.opacity(0.15))
                    }
                    .frame(height: 120)
                    if let summary = HistoryStats.summary(points.map(\.latencyMs)) {
                        Text("平均 \(Int(summary.avg)) ms · P95 \(Int(summary.p95)) ms · 最高 \(Int(summary.max)) ms")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                chartCard("负载 / Swap %", history: history) { points in
                    Chart(points) { point in
                        LineMark(x: .value("时间", point.date),
                                 y: .value("负载", point.load1))
                            .foregroundStyle(.orange)
                        LineMark(x: .value("时间", point.date),
                                 y: .value("Swap", point.swap))
                            .foregroundStyle(.pink)
                    }
                    .frame(height: 120)
                    Text("橙负载 · 粉 Swap").font(.caption2).foregroundStyle(.secondary)
                }
                infoCard
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle(live.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                PulseIconButton(systemImage: "pencil", label: "编辑设备") { editing = true }
            }
        }
        .fullScreenCover(isPresented: $editing) {
            EditView(server: live, isNew: false) { value in
                if let i = store.servers.firstIndex(where: { $0.id == value.id }) {
                    store.servers[i] = value
                }
                store.scheduleExpiryReminders()
                Task { await store.refresh() }
            }
        }
        .refreshable { await store.refresh() }
        .task(id: "\(pointCount)-\(range.rawValue)-\(aggregation.rawValue)") {
            let points = store.history[server.id] ?? []
            let r = range; let mode = aggregation
            cachedHistory = await Task.detached(priority: .userInitiated) {
                HistoryStats.aggregate(r.filter(points), mode: mode)
            }.value
        }
        // CSV 随历史点数变化在后台重生成：只在进页面生成一次的话，
        // 停留期间的新数据导不出去；同步写文件又会卡滑动。
        .task(id: pointCount) {
            let server = live
            let history = store.history[server.id] ?? []
            csvURL = await Task.detached(priority: .utility) {
                guard !history.isEmpty else { return nil }
                // 固定文件名覆盖写：点数变化每 15 秒重生成时
                // 不在临时目录堆一串带时间戳的旧 CSV。
                let safe = server.name
                    .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
                    .joined(separator: "-")
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pulse-history-\(safe).csv")
                do {
                    try HistoryCSV.make(rows: [(serverName: server.name, points: history)])
                        .write(to: url, atomically: true, encoding: .utf8)
                    return url
                } catch { return nil }
            }.value
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text([live.region, live.host.isEmpty ? live.url : live.host]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                StatusPill(online: metrics?.online == true).equatable()
            }
            if let metrics, !metrics.online, !metrics.message.isEmpty {
                Label(metrics.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            HStack(spacing: 8) {
                RingGauge(title: "CPU", value: metrics?.cpu, size: 84).equatable()
                RingGauge(title: "Memory", value: metrics?.memory, size: 84).equatable()
                RingGauge(title: "Disk", value: metrics?.disk, size: 84).equatable()
            }
            Divider()
            HStack(spacing: 12) {
                Label(rate(metrics?.netIn), systemImage: "arrow.down")
                Label(rate(metrics?.netOut), systemImage: "arrow.up")
                Spacer()
                if let latency = metrics?.latencyMs { Text("\(Int(latency)) ms") }
                Text("运行 \(formatUptime(metrics?.uptime))")
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
        }
        .padding(PulseLayout.cardPadding)
        .heroGlass()
    }

    func actions(pointCount: Int) -> some View {
        VStack(spacing: 0) {
            if let csvURL {
                ShareLink(item: csvURL) {
                    MenuRow(title: "导出历史 CSV",
                            subtitle: "\(pointCount) 个点 · 保留 30 天",
                            systemImage: "chart.xyaxis.line", tint: .teal,
                            trailing: "导出 CSV")
                }
                .buttonStyle(.plain)
            } else {
                MenuRow(title: "导出历史 CSV", subtitle: "暂无历史，刷新两次后生成",
                        systemImage: "chart.xyaxis.line", tint: .teal)
            }
            Divider().padding(.leading, 44)
            Button { editing = true } label: {
                MenuRow(title: "编辑设备", systemImage: "pencil", tint: .blue)
            }.buttonStyle(.plain)
            Divider().padding(.leading, 44)
            Button { store.duplicateServer(live) } label: {
                MenuRow(title: "复制设备", systemImage: "doc.on.doc", tint: .indigo)
            }.buttonStyle(.plain)
            Divider().padding(.leading, 44)
            Button(role: .destructive) { confirmingDelete = true } label: {
                MenuRow(title: "删除设备", systemImage: "trash", tint: .red)
            }.buttonStyle(.plain)
        }
        .confirmationDialog("删除这台设备？", isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("删除 \(live.name)", role: .destructive) {
                store.deleteServer(live); dismiss()
            }
            Button("取消", role: .cancel) {}
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .plainCard()
    }

    var rangePicker: some View {
        VStack(spacing: 10) {
            Picker("时间范围", selection: $range) {
                ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("聚合", selection: $aggregation) {
                ForEach(ChartAggregation.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("历史保留 30 天；范围越大自动聚合，避免曲线卡顿。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }

    @ViewBuilder
    func chartCard<Content: View>(_ title: String, history: [HistoryPoint],
                                  @ViewBuilder content: @escaping ([HistoryPoint]) -> Content)
        -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if history.count < 2 {
                Text("刷新两次后显示曲线")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                content(history)
            }
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }

    var infoCard: some View {
        let m = metrics
        return VStack(alignment: .leading, spacing: 0) {
            Text("服务器信息").font(.headline).padding(.bottom, 4)
            InfoRow(label: "状态", value: m?.online == true ? "在线" : "离线")
            InfoRow(label: "负载", value: [m?.load1, m?.load5, m?.load15]
                .map { $0.map { String(format: "%.2f", $0) } ?? "—" }
                .joined(separator: " / "))
            InfoRow(label: "系统", value: (m?.os.isEmpty == false ? m?.os : nil) ?? "—")
            if let m, !m.hostname.isEmpty { InfoRow(label: "主机名", value: m.hostname) }
            if let m, !m.cpuModel.isEmpty {
                InfoRow(label: "CPU",
                        value: m.cpuModel + (m.cpuCores.map { " · \(Int($0)) 核" } ?? ""))
            } else if let cores = m?.cpuCores {
                InfoRow(label: "CPU 核数", value: "\(Int(cores)) 核")
            }
            if let m, !m.kernel.isEmpty { InfoRow(label: "内核", value: m.kernel) }
            if let m, !m.arch.isEmpty { InfoRow(label: "架构", value: m.arch) }
            if let m, !m.virtualization.isEmpty {
                InfoRow(label: "虚拟化", value: m.virtualization)
            }
            if let m, !m.gpu.isEmpty { InfoRow(label: "GPU", value: m.gpu) }
            if let used = m?.memUsed, let total = m?.memTotal {
                InfoRow(label: "内存用量", value: "\(bytes(used)) / \(bytes(total))")
            }
            if let used = m?.diskUsed, let total = m?.diskTotal {
                InfoRow(label: "磁盘用量", value: "\(bytes(used)) / \(bytes(total))")
            }
            if let used = m?.swapUsed, let total = m?.swapTotal, total > 0 {
                InfoRow(label: "Swap 用量", value: "\(bytes(used)) / \(bytes(total))")
            }
            if let connections = m?.connections {
                InfoRow(label: "连接数", value: "\(Int(connections))")
            }
            if let temp = m?.cpuTemp {
                InfoRow(label: "CPU 温度", value: String(format: "%.0f°C", temp))
            }
            if let gpuPercent = m?.gpuPercent {
                InfoRow(label: "GPU 占用", value: pct(gpuPercent))
            }
            if let docker = m?.dockerContainers {
                InfoRow(label: "Docker 容器", value: "\(Int(docker)) 个")
            }
            if !live.region.isEmpty { InfoRow(label: "地区", value: live.region) }
            if let price = live.priceText {
                InfoRow(label: "价格", value: price + (live.monthlyCost.map {
                    " · 月均 \(live.currency) \(String(format: "%.2f", $0))"
                } ?? ""))
            }
            InfoRow(label: "运行时间", value: formatUptime(m?.uptime))
            InfoRow(label: "流量",
                    value: bytes(m?.trafficIn) + " ↓ / " + bytes(m?.trafficOut) + " ↑")
            if live.trafficQuotaGB > 0 {
                let usage = TrafficQuota.cycleUsage(
                    currentTotal: m?.trafficTotal,
                    history: store.history[live.id] ?? [],
                    resetDay: live.trafficResetDay)
                InfoRow(label: "流量配额",
                        value: (usage.map { "本期 \(bytes($0))" } ?? "本期数据不足")
                            + " / \(Int(live.trafficQuotaGB)) GB · 每月 \(live.trafficResetDay) 日重置")
            }
            InfoRow(label: "到期", value: expiryText(live) ?? "未设置")
            InfoRow(label: "Swap", value: pct(m?.swap))
            InfoRow(label: "进程数", value: m?.processCount.map { "\(Int($0))" } ?? "—")
            InfoRow(label: "延迟", value: m?.latencyMs.map { "\(Int($0)) ms" } ?? "—")
            InfoRow(label: "信息", value: (m?.message.isEmpty == false ? m?.message : nil) ?? "—")
            InfoRow(label: "更新",
                    value: m?.updatedAt.formatted(date: .omitted, time: .standard) ?? "—")
        }
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }
}

// MARK: - 添加 / 编辑设备（全屏 cover，标题与入口一致）

struct EditView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var store: ServerStore
    @State var server: ServerNode
    @State private var hasExpiry = false
    @State private var expiry = Date()
    @State private var testing = false
    @State private var testResult = ""
    let isNew: Bool
    let save: (ServerNode) -> Void

    var body: some View {
        NavigationStack {
            Form {
                if !server.validationIssues.isEmpty {
                    Section {
                        ForEach(server.validationIssues, id: \.self) { issue in
                            Label(issue, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.footnote)
                        }
                    }
                }
                Section("基本信息") {
                    TextField("名称", text: $server.name)
                    TextField("主机 / IP", text: $server.host)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("分组", text: $server.group)
                    TextField("地区（如 JP / US / 香港）", text: $server.region)
                    TextField("标签（逗号分隔）", text: $server.tags)
                    Picker("站点", selection: Binding(
                        get: { server.siteID ?? store.sites.first?.id ?? UUID() },
                        set: { server.siteID = $0 }
                    )) {
                        ForEach(store.sites) { site in Text(site.name).tag(site.id) }
                    }
                }
                Section {
                    Picker("连接方式", selection: $server.kind) {
                        ForEach(ProbeKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if server.kind == .tcpPing {
                        Stepper("TCP 端口 \(server.port)", value: $server.port, in: 1...65535)
                    } else {
                        TextField(server.kind == .customJSON
                                  ? "Agent URL（如 http://服务器:9100/metrics，只填主机也可）"
                                  : "探活 URL", text: $server.url)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        SecureField("Token / API Key（可选）", text: $server.token)
                    }
                } header: {
                    Text("连接方式")
                } footer: {
                    if !server.token.isEmpty,
                       (try? ProbeURL.build(server))?.scheme == "http" {
                        Text("当前是明文 http，Token 会明文发送；只建议在局域网/tailnet 内用，公网请用 https。")
                            .foregroundStyle(.orange)
                    } else {
                        Text("只用自己的连接：自建 Agent 拉指标，HTTP / TCP 只探活。")
                    }
                }
                Section {
                    Button(testing ? "测试中…" : "测试连接") {
                        testing = true
                        testResult = ""
                        Task {
                            let m = await ProbeClient.fetch(server)
                            testResult = m.online
                                ? "连接成功\(m.latencyMs.map { "，延迟 \(Int($0)) ms" } ?? "")\(m.cpu.map { "，CPU \(Int($0))%" } ?? "")"
                                : "连接失败：\(m.message.isEmpty ? "离线" : m.message)"
                            testing = false
                        }
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                    .disabled(testing || !server.validationIssues.isEmpty)
                    if !testResult.isEmpty {
                        Text(testResult).font(.footnote)
                            .foregroundStyle(testResult.hasPrefix("连接成功") ? .green : .red)
                    }
                }
                Section("到期与流量") {
                    Toggle("设置到期日", isOn: $hasExpiry)
                    if hasExpiry {
                        DatePicker("到期日", selection: $expiry, displayedComponents: .date)
                        Stepper("提前 \(server.expiryRemindDays) 天提醒",
                                value: $server.expiryRemindDays, in: 0...90)
                    }
                    HStack {
                        Text("流量配额 GB（0 不限）")
                        Spacer()
                        TextField("0", value: $server.trafficQuotaGB, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .frame(width: 100)
                    }
                    Stepper("每月 \(server.trafficResetDay) 日重置",
                            value: $server.trafficResetDay, in: 1...31)
                    HStack {
                        Text("续费价格")
                        TextField("0", value: $server.price, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        TextField("币种", text: $server.currency).frame(width: 64)
                            .textInputAutocapitalization(.characters)
                    }
                    Picker("账期", selection: $server.billingCycleDays) {
                        Text("每月").tag(30); Text("每季").tag(90)
                        Text("半年").tag(180); Text("每年").tag(365); Text("两年").tag(730)
                    }
                }
                Section("告警") {
                    Toggle("开启告警", isOn: $server.alertsEnabled)
                    Stepper("CPU > \(Int(server.cpuAlert))%",
                            value: $server.cpuAlert, in: 50...100, step: 5)
                    Stepper("内存 > \(Int(server.memAlert))%",
                            value: $server.memAlert, in: 50...100, step: 5)
                    Stepper("磁盘 > \(Int(server.diskAlert))%",
                            value: $server.diskAlert, in: 50...100, step: 5)
                    Stepper(server.swapAlert > 0
                            ? "Swap > \(Int(server.swapAlert))%" : "Swap 告警：关",
                            value: $server.swapAlert, in: 0...100, step: 5)
                    Stepper(server.loadAlert > 0
                            ? "负载 > \(String(format: "%.1f", server.loadAlert))"
                            : "负载告警：关",
                            value: $server.loadAlert, in: 0...64, step: 0.5)
                    Stepper(server.latencyAlertMs > 0
                            ? "延迟 > \(server.latencyAlertMs) ms" : "延迟告警：关",
                            value: $server.latencyAlertMs, in: 0...5000, step: 100)
                }
            }
            .pulsePage()
            .navigationTitle(isNew ? "添加设备" : "编辑设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minWidth: PulseLayout.iconButtonSize,
                               minHeight: PulseLayout.iconButtonSize)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(isNew ? "添加设备" : "保存") {
                    server.expiryDate = hasExpiry ? expiry : nil
                    save(server)
                    dismiss()
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(!server.validationIssues.isEmpty)
                .padding(.horizontal, PulseLayout.page)
                .padding(.vertical, 8)
                .background(NexusPalette.pageBackground)
            }
            .onAppear {
                hasExpiry = server.expiryDate != nil
                expiry = server.expiryDate ?? Date()
            }
        }
    }
}

// MARK: - 告警

struct AlertsView: View {
    @EnvironmentObject var store: ServerStore

    // 当前问题 / 到期列表整页只算一次；拆成带明确类型的计算属性，
    // 避免 body 表达式过大导致编译器 type-check 超时。
    private var issues: [AlertIssueItem] {
        var result: [AlertIssueItem] = []
        for server in store.servers {
            guard let metrics = store.metrics[server.id] else { continue }
            let usageGB: Double? = server.trafficQuotaGB > 0
                ? TrafficQuota.cycleUsage(
                    currentTotal: metrics.trafficTotal,
                    history: store.history[server.id] ?? [],
                    resetDay: server.trafficResetDay).map { $0 / 1073741824 }
                : nil
            let messages: [String] = AlertEngine.messages(
                server: server, metrics: metrics, trafficUsageGB: usageGB)
            if !messages.isEmpty {
                result.append(AlertIssueItem(server: server, messages: messages))
            }
        }
        return result
    }

    private var expiring: [ServerNode] {
        store.servers
            .filter { $0.daysToExpiry != nil }
            .sorted { ($0.daysToExpiry ?? 9999) < ($1.daysToExpiry ?? 9999) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                issuesSection(items: issues)
                expirySection(servers: expiring)
                thresholdSection
                notifySection
                footnote
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("告警")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SettingsGearLink()
            }
        }
    }

    @ViewBuilder
    private func issuesSection(items: [AlertIssueItem]) -> some View {
        SectionHeader(title: "当前问题",
                      trailing: items.isEmpty ? nil : "\(items.count) 台")
        if store.servers.isEmpty {
            EmptyStateCard(systemImage: "server.rack", title: "还没有设备",
                           message: "先去「设备」页添加设备。")
        } else if items.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("一切正常").font(.headline)
                Spacer()
            }
            .padding(PulseLayout.cardPadding)
            .plainCard()
        } else {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 48) }
                    NavigationLink { DetailView(server: item.server) } label: { AlertIssueRow(item: item) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, PulseLayout.cardPadding)
            .plainCard()
        }
    }

    @ViewBuilder
    private func expirySection(servers: [ServerNode]) -> some View {
        SectionHeader(title: "到期提醒",
                      trailing: servers.isEmpty ? nil : "\(servers.count) 台")
        if servers.isEmpty {
            Text("还没有设置到期日的服务器")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(PulseLayout.cardPadding)
                .plainCard()
        } else {
            VStack(spacing: 0) {
                ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                    if index > 0 { Divider().padding(.leading, 48) }
                    NavigationLink { DetailView(server: server) } label: { AlertExpiryRow(server: server) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, PulseLayout.cardPadding)
            .plainCard()
        }
    }

    @ViewBuilder
    private var thresholdSection: some View {
        SectionHeader(title: "阈值告警")
        VStack(spacing: 0) {
            ForEach(Array(store.servers.enumerated()), id: \.element.id) { index, server in
                if index > 0 { Divider().padding(.leading, 48) }
                NavigationLink { DetailView(server: server) } label: {
                    AlertThresholdRow(server: server,
                                      online: store.metrics[server.id]?.online)
                }.buttonStyle(.plain)
            }
            if store.servers.isEmpty {
                Text("还没有服务器").foregroundStyle(.secondary)
                    .frame(minHeight: PulseLayout.menuRowHeight)
            }
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .plainCard()
    }

    /// 通知渠道入口：离线/阈值告警同步转发 Webhook / Telegram / Bark
    /// （配置页 NotifyChannelsView 在 OpsView.swift，设置里也有同一入口）。
    @ViewBuilder
    private var notifySection: some View {
        SectionHeader(title: "通知渠道")
        VStack(spacing: 0) {
            NavigationLink { NotifyChannelsView() } label: {
                MenuRow(title: "通知渠道",
                        subtitle: "告警转发 Webhook / Telegram / Bark",
                        systemImage: "paperplane", tint: .red)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .plainCard()
    }

    private var footnote: some View {
        Text("防抖：连续命中 \(store.alertConfirmCount) 次才发告警通知，恢复也要连续 \(store.alertConfirmCount) 次，避免抖动刷屏。在右上角「设置 → 刷新与后台」里可改次数。")
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AlertIssueItem: Identifiable {
    let server: ServerNode
    let messages: [String]
    var id: UUID { server.id }
}

private struct AlertIssueRow: View {
    let item: AlertIssueItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .frame(width: 36, height: 36)
                .background(Color.red.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.server.name).lineLimit(1)
                Text(item.messages.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(minHeight: PulseLayout.menuRowHeight)
    }
}

private struct AlertExpiryRow: View {
    let server: ServerNode

    private var iconColor: Color {
        let days: Int = server.daysToExpiry ?? 99
        if days < 0 { return .red }
        if days <= server.expiryRemindDays { return .orange }
        return .secondary
    }

    private var dateText: String {
        server.expiryDate?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar.badge.clock")
                .foregroundStyle(iconColor)
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name).lineLimit(1)
                Text(dateText)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(expiryText(server) ?? "").font(.caption.bold())
        }
        .frame(minHeight: PulseLayout.menuRowHeight)
    }
}

private struct AlertThresholdRow: View {
    let server: ServerNode
    let online: Bool?

    private var iconName: String {
        guard let online else { return "questionmark.circle" }
        return online ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private var iconColor: Color {
        guard let online else { return .secondary }
        return online ? .green : .red
    }

    private var thresholdText: String {
        var parts: [String] = ["CPU>\(Int(server.cpuAlert))%",
                               "内存>\(Int(server.memAlert))%",
                               "磁盘>\(Int(server.diskAlert))%"]
        if server.swapAlert > 0 { parts.append("Swap>\(Int(server.swapAlert))%") }
        if server.loadAlert > 0 {
            parts.append("负载>\(String(format: "%.1f", server.loadAlert))")
        }
        if server.latencyAlertMs > 0 { parts.append("延迟>\(server.latencyAlertMs)ms") }
        return parts.joined(separator: " ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name).lineLimit(1)
                Text(thresholdText)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(server.alertsEnabled ? "开" : "关")
                .foregroundStyle(.secondary)
        }
        .frame(minHeight: PulseLayout.menuRowHeight)
    }
}

// MARK: - 设置（一级目录 → 子页，入口名 = 子页标题，不再一页混排所有设置）

struct SettingsView: View {
    @EnvironmentObject var store: ServerStore
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.nexus.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue

    var body: some View {
        ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                SectionHeader(title: "通用")
                VStack(spacing: 0) {
                    NavigationLink { SitesSettingsView() } label: {
                        MenuRow(title: "站点",
                                subtitle: "当前：\(store.currentSite?.name ?? "默认站点")",
                                systemImage: "building.2", tint: .blue,
                                trailing: "\(store.sites.count) 个")
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 44)
                    NavigationLink { AppearanceSettingsView() } label: {
                        MenuRow(title: "外观",
                                subtitle: "\(themeRaw) · \(appearanceRaw)",
                                systemImage: "paintpalette", tint: .purple)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 44)
                    NavigationLink { RefreshSettingsView() } label: {
                        MenuRow(title: "刷新与后台",
                                subtitle: "每 \(Int(max(store.intervalSec, 3))) 秒刷新 · 后台巡检\(store.backgroundAlerts ? "开" : "关")",
                                systemImage: "arrow.clockwise", tint: .green)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()

                SectionHeader(title: "数据")
                VStack(spacing: 0) {
                    NavigationLink { BackupSettingsView() } label: {
                        MenuRow(title: "备份与恢复",
                                subtitle: "导出 / 导入配置 JSON",
                                systemImage: "externaldrive", tint: .orange)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 44)
                    NavigationLink { DataSettingsView() } label: {
                        MenuRow(title: "历史与通知权限",
                                subtitle: "历史曲线 \(store.historyPointCount) 个点",
                                systemImage: "chart.xyaxis.line", tint: .cyan)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 44)
                    NavigationLink { NotifyChannelsView() } label: {
                        MenuRow(title: "通知渠道",
                                subtitle: "告警转发 Webhook / Telegram / Bark",
                                systemImage: "paperplane", tint: .red)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 44)
                    NavigationLink { WidgetSettingsView() } label: {
                        MenuRow(title: "小组件",
                                subtitle: store.widgetServerIDs.isEmpty
                                    ? "显示当前站点总览"
                                    : "已选 \(store.widgetServerIDs.count)/8 台",
                                systemImage: "rectangle.on.rectangle", tint: .pink)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()

                SectionHeader(title: "关于")
                VStack(spacing: 0) {
                    NavigationLink { AboutSettingsView() } label: {
                        MenuRow(title: "连接与 Agent 安装",
                                subtitle: "连接方式与 Agent 安装",
                                systemImage: "info.circle", tint: .gray)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SitesSettingsView: View {
    @EnvironmentObject var store: ServerStore
    @State private var newSiteName = ""
    @State private var deletingSite: Site?

    var body: some View {
        Form {
            Section("站点") {
                ForEach(store.sites) { site in
                    HStack {
                        Text(site.name)
                        Spacer()
                        Text("\(store.servers.filter { $0.siteID == site.id }.count) 台")
                            .font(.caption).foregroundStyle(.secondary)
                        if store.currentSiteID == site.id {
                            Image(systemName: "checkmark").foregroundStyle(.green)
                        }
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.currentSiteID = site.id
                        store.publishSnapshot()
                    }
                    .swipeActions {
                        if store.sites.count > 1 {
                            // 删站点会连带删掉站内所有服务器，必须先确认。
                            Button("删除", role: .destructive) { deletingSite = site }
                        }
                    }
                }
            }
            Section("添加站点") {
                TextField("新站点名称", text: $newSiteName)
                Button("添加站点") {
                    store.addSite(name: newSiteName, baseURL: "", token: "")
                    newSiteName = ""
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
            }
        }
        .pulsePage()
        .navigationTitle("站点")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除站点「\(deletingSite?.name ?? "")」？",
                            isPresented: Binding(
                                get: { deletingSite != nil },
                                set: { if !$0 { deletingSite = nil } }),
                            titleVisibility: .visible) {
            Button("删除站点和站内服务器", role: .destructive) {
                if let deletingSite { store.deleteSite(deletingSite) }
                deletingSite = nil
            }
            Button("取消", role: .cancel) { deletingSite = nil }
        } message: {
            Text("站内 \(deletingSite.map { site in store.servers.filter { $0.siteID == site.id }.count } ?? 0) 台服务器和它们的历史曲线会一起删掉，不能恢复。")
        }
    }
}

struct AppearanceSettingsView: View {
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.nexus.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue

    var body: some View {
        Form {
            Section("强调色") {
                ForEach(PulseTheme.allCases) { theme in
                    Button {
                        themeRaw = theme.rawValue
                    } label: {
                        HStack(spacing: 12) {
                            Circle().fill(theme.color).frame(width: 22, height: 22)
                            Text(theme.rawValue).foregroundStyle(.primary)
                            Spacer()
                            if themeRaw == theme.rawValue {
                                Image(systemName: "checkmark").foregroundStyle(.green)
                            }
                        }
                        .frame(minHeight: PulseLayout.iconButtonSize)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Section("外观") {
                Picker("外观", selection: $appearanceRaw) {
                    ForEach(PulseAppearance.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                Text("本地主题即时生效。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .pulsePage()
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RefreshSettingsView: View {
    @EnvironmentObject var store: ServerStore

    var body: some View {
        Form {
            Section {
                // 最快 3 秒：1 秒全表刷新既卡滑动又耗电，派生数据来不及画完。
                Stepper("实时刷新：每 \(Int(max(store.intervalSec, 3))) 秒",
                        value: $store.intervalSec, in: 3...300, step: 1)
                    .onChange(of: store.intervalSec) { _ in store.restartTimer() }
                Toggle("后台巡检告警", isOn: $store.backgroundAlerts)
                    .onChange(of: store.backgroundAlerts) { on in
                        if on { store.requestNotificationAuthorization() }
                    }
                Stepper("告警防抖：连续 \(store.alertConfirmCount) 次才通知",
                        value: $store.alertConfirmCount, in: 1...10)
            } footer: {
                Text("离线和阈值告警都要连续命中这么多次才发通知，恢复通知同理。1 次 = 立即通知；默认 3 次，前台约 \(Int(max(store.intervalSec, 3)) * store.alertConfirmCount) 秒确认。后台由系统择机唤醒（约 15 分钟起），刷当前站点，离线/超阈值/到期会发通知。")
            }
        }
        .pulsePage()
        .navigationTitle("刷新与后台")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BackupSettingsView: View {
    @EnvironmentObject var store: ServerStore
    @State private var importText = ""
    @State private var importResult = ""
    @State private var copiedBackup = false
    @State private var backupText = ""

    var body: some View {
        Form {
            Section("导出") {
                ShareLink(item: backupText) {
                    Label("导出配置（分享 JSON）", systemImage: "square.and.arrow.up")
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                Button {
                    UIPasteboard.general.string = backupText
                    copiedBackup = true
                } label: {
                    Label(copiedBackup ? "已复制到剪贴板" : "复制配置 JSON",
                          systemImage: "doc.on.doc")
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                Text("Token 只存钥匙串，备份里不含 Token；恢复后需重新填 Token（旧版备份里的 Token 导入时会自动迁入钥匙串）。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("导入") {
                TextEditor(text: $importText)
                    .frame(minHeight: 120)
                    .overlay(alignment: .topLeading) {
                        if importText.isEmpty {
                            Text("把备份 JSON 粘贴到这里")
                                .foregroundStyle(.secondary)
                                .padding(.top, 8).padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                    }
                Button("合并导入") {
                    importResult = store.importBackup(importText)
                    if importResult.hasPrefix("导入完成") {
                        importText = ""
                        backupText = store.exportBackup()
                    }
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text("导入为合并：重复的服务器会跳过，不会覆盖现有配置。")
                    .font(.footnote).foregroundStyle(.secondary)
                if !importResult.isEmpty {
                    Text(importResult).font(.footnote)
                }
            }
        }
        .pulsePage()
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        // 导出 JSON 只在进页面/导入后生成一次，不随每轮刷新重编码。
        .onAppear { if backupText.isEmpty { backupText = store.exportBackup() } }
    }
}

struct DataSettingsView: View {
    @EnvironmentObject var store: ServerStore
    @State private var confirmingClearHistory = false
    @State private var allCSVURL: URL?
    @State private var notifStatus = "检查中…"

    var body: some View {
        Form {
            Section("历史曲线") {
                HStack {
                    Text("历史数据")
                    Spacer()
                    Text("\(store.historyPointCount) 个点 · 保留 30 天")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                if let allCSVURL {
                    ShareLink(item: allCSVURL) {
                        Label("导出全部历史 CSV", systemImage: "square.and.arrow.up")
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                }
                Button("清空历史曲线", role: .destructive) {
                    confirmingClearHistory = true
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                .disabled(store.historyPointCount == 0)
            }
            Section("通知") {
                HStack {
                    Text("通知权限")
                    Spacer()
                    Text(notifStatus).font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                if notifStatus == "已关闭" {
                    Button("去系统设置开启通知") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                }
            }
        }
        .pulsePage()
        .navigationTitle("历史与通知权限")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // 全量历史 CSV 后台生成，进页面不在主线程同步写文件卡滑动。
            let servers = store.servers
            let history = store.history
            allCSVURL = await Task.detached(priority: .utility) {
                let rows = servers.map { (serverName: $0.name, points: history[$0.id] ?? []) }
                guard rows.contains(where: { !$0.points.isEmpty }) else { return nil }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pulse-history-all.csv")
                do {
                    try HistoryCSV.make(rows: rows)
                        .write(to: url, atomically: true, encoding: .utf8)
                    return url
                } catch { return nil }
            }.value
        }
        .confirmationDialog("清空全部历史曲线？", isPresented: $confirmingClearHistory,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) { store.clearHistory() }
            Button("取消", role: .cancel) {}
        }
        .task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: notifStatus = "已开启"
            case .denied: notifStatus = "已关闭"
            default: notifStatus = "未决定"
            }
        }
    }
}

struct WidgetSettingsView: View {
    @EnvironmentObject var store: ServerStore

    var body: some View {
        Form {
            Section {
                Text("长按桌面添加 Nexus 小组件。不选服务器时显示当前站点总览；选了就只显示选中的（已选 \(store.widgetServerIDs.count)/8 台，可跨站点）。自签时 App 与小组件都要带 App Group（group.com.example.pulse）。")
                    .font(.footnote)
            }
            Section("显示的服务器") {
                if store.servers.isEmpty {
                    Text("还没有服务器").foregroundStyle(.secondary)
                }
                ForEach(store.servers) { server in
                    HStack(spacing: 12) {
                        Image(systemName: store.widgetServerIDs.contains(server.id)
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(store.widgetServerIDs.contains(server.id)
                                             ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name)
                            Text(store.sites.first { $0.id == server.siteID }?.name ?? "")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let index = store.widgetServerIDs.firstIndex(of: server.id) {
                            Text("#\(index + 1)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                    .contentShape(Rectangle())
                    .onTapGesture { store.toggleWidgetServer(server) }
                }
                if !store.widgetServerIDs.isEmpty {
                    Button("清除选择（回到总览）") {
                        store.widgetServerIDs = []
                        store.publishSnapshot()
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                }
            }
        }
        .pulsePage()
        .navigationTitle("小组件")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AboutSettingsView: View {
    var body: some View {
        ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("连接方式").font(.headline)
                    Text("只用自己的连接：服务器跑 agent/pulse-agent.py，添加服务器时连接方式选「自建 Agent」，URL 填 http://服务器:9100/metrics；HTTP / TCP 探活只看在线与延迟。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(PulseLayout.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainCard()
                VStack(alignment: .leading, spacing: 10) {
                    Text("版本").font(.headline)
                    Text("Nexus \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")（\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")）")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(PulseLayout.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainCard()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Agent 安装").font(.headline)
                    Text("在服务器上运行自带 agent（纯 Python 标准库），然后添加服务器选「自建 Agent」，地址填 http://服务器IP:9100/metrics。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("复制安装命令") {
                        UIPasteboard.general.string =
                            "curl -fsSL https://raw.githubusercontent.com/gaoda212/pulse-server-probe-ios/main/agent/pulse-agent.py -o pulse-agent.py && PULSE_TOKEN=改成你的密码 python3 pulse-agent.py"
                    }
                    .buttonStyle(PulseSecondaryButtonStyle())
                }
                .padding(PulseLayout.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainCard()
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("连接与 Agent 安装")
        .navigationBarTitleDisplayMode(.inline)
    }
}
