import SwiftUI
import Charts
import UIKit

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
// MARK: - 根视图：底栏 Surge / R2S / Tailscale / MCP / 设置（设置单列一页）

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
            NavigationStack { SettingsView() }
                .environmentObject(store)
                .environmentObject(surgeStore)
                .tag(PulseTab.settings)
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
    @State private var range: HistoryRange = .h1
    @State private var aggregation: ChartAggregation = .raw
    @State private var editing = false
    @State private var cachedHistory: [HistoryPoint] = []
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

// MARK: - 设置（只留「通用」与「关于」两区，不再堆子页）
//
// 链接信息已写死（HomeNetwork）、R2S 自动预填、Tailscale 直连
// Agent，站点/备份/小组件/通知渠道等旧入口全部撤掉。通用区
// 直接放常用项（外观、刷新、Surge Key），不点进子页；关于区
// 放版本与 Agent 说明。

struct SettingsView: View {
    @EnvironmentObject var store: ServerStore
    @EnvironmentObject var surgeStore: SurgeMCPStore
    @State private var editingSurgeConnection = false
    @State private var copiedInstall = false
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.nexus.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PulseLayout.cardSpacing) {
                SectionHeader(title: "通用")
                generalCard
                SectionHeader(title: "关于")
                aboutCard
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            .padding(.bottom, 72)
        }
        .pulsePage()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $editingSurgeConnection) {
            SurgeMCPConfigEditView(
                endpoint: surgeStore.config.endpoint,
                hasSavedKey: surgeStore.isConfigured
            ) { endpoint, newKey in
                surgeStore.setEndpoint(endpoint)
                if let newKey {
                    surgeStore.setKey(newKey)
                } else {
                    Task { await surgeStore.refresh() }
                }
            }
        }
    }

    private var generalCard: some View {
        VStack(spacing: 0) {
            // 外观：分段直接选，不进子页。
            VStack(alignment: .leading, spacing: 8) {
                Text("外观").font(.body)
                Picker("外观", selection: $appearanceRaw) {
                    ForEach(PulseAppearance.allCases) {
                        Text($0.rawValue).tag($0.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 10)
            Divider()
            // 强调色：一排色点直接选。
            HStack(spacing: 12) {
                Text("强调色").font(.body)
                Spacer()
                ForEach(PulseTheme.allCases) { theme in
                    Button {
                        themeRaw = theme.rawValue
                    } label: {
                        Circle()
                            .fill(theme.color)
                            .frame(width: 26, height: 26)
                            .overlay(Circle().stroke(
                                themeRaw == theme.rawValue
                                    ? Color.primary : Color.clear,
                                lineWidth: 2))
                            .frame(width: 36, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("强调色 \(theme.rawValue)")
                    .accessibilityAddTraits(themeRaw == theme.rawValue
                        ? [.isButton, .isSelected] : [.isButton])
                }
            }
            Divider()
            Stepper("刷新间隔：每 \(Int(max(store.intervalSec, 3))) 秒",
                    value: $store.intervalSec, in: 3...300, step: 1)
                .onChange(of: store.intervalSec) { _ in store.restartTimer() }
                .frame(minHeight: PulseLayout.iconButtonSize)
            Divider()
            Toggle("后台巡检告警", isOn: $store.backgroundAlerts)
                .onChange(of: store.backgroundAlerts) { on in
                    if on { store.requestNotificationAuthorization() }
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
            Divider()
            // Surge 地址已写死，只剩 Key 需要填一次（存钥匙串）。
            Button { editingSurgeConnection = true } label: {
                MenuRow(title: "Surge 连接",
                        subtitle: surgeStore.isConfigured
                            ? "已连接，Key 已保存" : "还没填 Key，点这里填",
                        systemImage: "antenna.radiowaves.left.and.right",
                        tint: .blue)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .plainCard()
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            InfoRow(label: "应用", value: "Nexus")
            InfoRow(label: "版本", value: versionText)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("连接方式").font(.body)
                Text("只用自己的连接：R2S 跑自建 Agent（地址已写死、"
                     + "局域网/tailnet 内免 Key），Surge 走 MCP，"
                     + "Tailscale 数据直连 R2S Agent。打开就能看，不用填地址。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button(copiedInstall ? "已复制安装命令" : "复制 Agent 安装命令") {
                    UIPasteboard.general.string =
                        "curl -fsSL https://raw.githubusercontent.com/gaoda212/pulse-server-probe-ios/main/agent/pulse-agent.py -o pulse-agent.py && PULSE_TOKEN=改成你的密码 python3 pulse-agent.py"
                    copiedInstall = true
                }
                .buttonStyle(PulseSecondaryButtonStyle())
                .padding(.top, 4)
            }
            .padding(.vertical, 10)
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .plainCard()
    }

    private var versionText: String {
        let short = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short)（\(build)）"
    }
}
