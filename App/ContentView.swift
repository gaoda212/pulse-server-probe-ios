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
/// 设置入口：只放 Surge 页左上角一个（带文字的「设置」），
/// 不在每个界面重复出现（2026-12-27 用户反馈）。
/// 点进去是 SettingsView（站点/外观/刷新与后台/备份与恢复/
/// 历史与通知权限/通知渠道/小组件/连接与 Agent 安装）。
/// Surge、Tailscale 自己的连接设置在各自右上角，用文字区分。
struct SettingsGearLink: View {
    var body: some View {
        NavigationLink { SettingsView() } label: {
            HStack(spacing: 4) {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .semibold))
                Text("设置").font(.subheadline.weight(.semibold))
            }
            .frame(minHeight: PulseLayout.iconButtonSize)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("设置")
    }
}

// MARK: - 根视图：底栏 Surge / R2S / Tailscale / MCP；设置只在 Surge 页左上角

struct ContentView: View {
    // 根视图不观察 Store（普通 let 传入）：任一数据发布不再
    // 让根视图+四页+药丸整树重算，各页自己观察自己的 Store。
    let store: ServerStore
    let surgeStore: SurgeMCPStore
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.nexus.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue
    @State private var tab: PulseTab = .surge
    @AppStorage("nexusStyleV2") private var nexusStyleApplied = false
    @State private var keyboardVisible = false

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { SurgeControlView(store: surgeStore) }
                .environmentObject(store)
                .environmentObject(surgeStore)
                .tag(PulseTab.surge)
            NavigationStack { R2SPageView() }
                .environmentObject(store)
                .tag(PulseTab.r2s)
            NavigationStack { TailscaleView() }
                .tag(PulseTab.tailscale)
            NavigationStack { MCPCommandsView() }
                .environmentObject(surgeStore)
                .tag(PulseTab.mcp)
        }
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

}

/// R2S 页（nanopi-r2s 设备详情，含它自己的告警）。
/// 独立视图自己观察 ServerStore，数据变化只重算这一页。
struct R2SPageView: View {
    @EnvironmentObject var store: ServerStore

    /// R2S 设备：按预填地址/名称认，改过名也认地址。
    private var r2sServer: ServerNode? {
        store.servers.first {
            $0.host.contains(HomeNetwork.r2sLANHost) || $0.url.contains(HomeNetwork.r2sLANHost)
                || $0.name.lowercased().contains("r2s")
        }
    }

    @ViewBuilder var body: some View {
        if let r2sServer {
            DetailView(server: r2sServer)
        } else {
            ScrollView {
                EmptyStateCard(
                    systemImage: "server.rack",
                    title: "还没有 nanopi-r2s",
                    message: "点下面直接加好（地址已预填，不用填），"
                        + "Agent 在局域网/tailnet 内免 Key。",
                    actionTitle: "添加 nanopi-r2s") {
                        addR2S()
                    }
                    .padding(.horizontal, PulseLayout.page)
                    .padding(.vertical, PulseLayout.cardSpacing)
            }
            .pulsePage()
            .navigationTitle("R2S")
        }
    }

    private func addR2S() {
        var r2s = ServerNode(name: "nanopi-r2s")
        r2s.siteID = store.currentSite?.id
        r2s.host = HomeNetwork.r2sLANHost
        r2s.kind = .customJSON
        r2s.url = HomeNetwork.r2sMetricsURL
        r2s.group = "家庭网络"
        store.servers.insert(r2s, at: 0)
        store.requestNotificationAuthorization()
        Task { await store.refresh() }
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
                coreMetrics
                tailscaleSummary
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
                actions(pointCount: pointCount)
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            .padding(.bottom, 72)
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
            let aggregated = await Task.detached(priority: .userInitiated) {
                HistoryStats.aggregate(r.filter(points), mode: mode)
            }.value
            // detached 不随 .task 取消：范围/聚合已切换时旧结果
            // 不能盖掉新结果。
            if !Task.isCancelled { cachedHistory = aggregated }
        }
        // CSV 随历史点数变化在后台重生成：只在进页面生成一次的话，
        // 停留期间的新数据导不出去；同步写文件又会卡滑动。
        .task(id: pointCount / 20) {
            let server = live
            let history = store.history[server.id] ?? []
            // 显式 URL?：闭包里 return nil 与 return url 并存且
            // let 无标注时，nil 无上下文类型，推断失败编译不过。
            let generated: URL? = await Task.detached(priority: .utility) { () -> URL? in
                guard !history.isEmpty else { return nil }
                // 固定文件名覆盖写：点数变化每 15 秒重生成时
                // 不在临时目录堆一串带时间戳的旧 CSV。
                let safe = server.name
                    .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
                    .joined(separator: "-")
                // 带 id 后缀：同名设备不互相覆盖对方的导出文件。
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "pulse-history-\(safe)-\(server.id.uuidString.prefix(8)).csv")
                do {
                    try HistoryCSV.make(rows: [(serverName: server.name, points: history)])
                        .write(to: url, atomically: true, encoding: .utf8)
                    return url
                } catch { return nil }
            }.value
            if !Task.isCancelled { csvURL = generated }
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    // URL 可能夹 ?token=…，详情头同卡片口径剥凭据再显示。
                    Text([live.region,
                          live.host.isEmpty
                              ? ConfigBackup.stripURLCredentials(live.url)
                              : live.host]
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
            if let metrics {
                let issues = AlertEngine.issues(server: live, metrics: metrics)
                    .filter { $0.key != "traffic" }
                if !issues.isEmpty {
                    Label(issues.map(\.message).joined(separator: " · "),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold()).foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            HStack(spacing: 8) {
                RingGauge(title: "CPU", value: metrics?.cpu, size: 84).equatable()
                RingGauge(title: "Memory", value: metrics?.memory, size: 84).equatable()
                RingGauge(title: "Disk", value: metrics?.disk, size: 84).equatable()
            }
            Divider()
            HStack(spacing: 12) {
                Spacer()
                if let latency = metrics?.latencyMs { Text("\(Int(latency)) ms") }
                Text("运行 \(formatUptime(metrics?.uptime))")
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
        }
        .padding(PulseLayout.cardPadding)
        .heroGlass()
    }

    /// 核心指标一级网格：温度/负载/用量/连接/进程/Docker/速率，
    /// 不再埋在系统信息卡底部。累计流量与到期按用户要求不展示。
    @ViewBuilder
    var coreMetrics: some View {
        let m = metrics
        VStack(alignment: .leading, spacing: 10) {
            Text("核心指标").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 8) {
                metricTile("CPU 温度", m?.cpuTemp.map {
                    String(format: "%.0f°C", $0) } ?? "—")
                metricTile("负载 1/5/15 分钟", [m?.load1, m?.load5, m?.load15]
                    .map { $0.map { String(format: "%.2f", $0) } ?? "—" }
                    .joined(separator: " / "))
                metricTile("内存用量", usageText(m?.memUsed, m?.memTotal))
                metricTile("磁盘用量", usageText(m?.diskUsed, m?.diskTotal))
                metricTile("Swap", pct(m?.swap) + " · "
                    + usageText(m?.swapUsed, m?.swapTotal))
                metricTile("连接数", m?.connections.map { "\(Int($0))" } ?? "—")
                metricTile("进程数", m?.processCount.map { "\(Int($0))" } ?? "—")
                metricTile("Docker 容器",
                           m?.dockerContainers.map { "\(Int($0)) 个" } ?? "—")
                metricTile("下行速率", m?.netIn.map { bytes($0) + "/s" } ?? "—")
                metricTile("上行速率", m?.netOut.map { bytes($0) + "/s" } ?? "—")
                if let gpuPercent = m?.gpuPercent {
                    metricTile("GPU 占用", pct(gpuPercent))
                }
            }
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }

    private func metricTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold()).lineLimit(1)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(NexusPalette.inset,
                    in: RoundedRectangle(cornerRadius: PulseLayout.insetRadius))
    }

    private func usageText(_ used: Double?, _ total: Double?) -> String {
        guard let used, let total, total > 0 else { return "—" }
        return "\(bytes(used)) / \(bytes(total))"
    }

    /// Tailscale 一行摘要，详情在 Tailscale 页，不在本页复制列表。
    @ViewBuilder
    var tailscaleSummary: some View {
        if let ts = metrics?.tailscale, !ts.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(NexusPalette.accent)
                Text("Tailscale 在线 \(ts.onlineCount)/\(ts.totalCount) 台"
                     + " · 直连 \(ts.directCount) · 中继 \(ts.relayedCount)"
                     + (ts.exitNodeCount > 0
                        ? " · 出口节点 \(ts.exitNodeCount)" : ""))
                    .font(.subheadline).lineLimit(2)
                Spacer()
            }
            .padding(PulseLayout.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainCard()
        }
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
            InfoRow(label: "运行时间", value: formatUptime(m?.uptime))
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
                    save(server)
                    dismiss()
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(!server.validationIssues.isEmpty)
                .padding(.horizontal, PulseLayout.page)
                .padding(.vertical, 8)
                .background(NexusPalette.pageBackground)
            }
        }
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
                                    ? "显示全部设备"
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
                Text("离线和阈值告警都要连续命中这么多次才发通知，恢复通知同理。1 次 = 立即通知；默认 3 次，前台约 \(Int(max(store.intervalSec, 3)) * store.alertConfirmCount) 秒确认。后台由系统择机唤醒（约 15 分钟起），刷当前站点，离线/超阈值会发通知。")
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
            allCSVURL = await Task.detached(priority: .utility) { () -> URL? in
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
                Text("长按桌面添加 Nexus 小组件。不选服务器时显示全部设备；选了就只显示选中的（已选 \(store.widgetServerIDs.count)/8 台，可跨站点）。自签时 App 与小组件都要带 App Group（group.com.example.pulse）。")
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
                    Button("清除选择（显示全部）") {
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
