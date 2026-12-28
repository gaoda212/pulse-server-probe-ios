import SwiftUI
import Charts

/// 本地外观：深浅色，设置页「通用」可换。强调色 PulseTheme 在 DesignSystem。
enum PulseAppearance: String, CaseIterable, Identifiable {
    case system = "跟随系统", light = "浅色", dark = "深色"
    var id: String { rawValue }
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}
// MARK: - 根视图：底栏 Surge / R2S / Tailscale / MCP / 设置（设置单列一页）

struct ContentView: View {
    // 根视图不观察 Store（普通 let 传入）：任一数据发布不再
    // 让根视图+五页整树重算，各页自己观察自己的 Store。
    let store: ServerStore
    let surgeStore: SurgeMCPStore
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.nexus.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue
    @State private var tab: PulseTab = .surge
    /// 上次异常退出横幅：首页直接提示+一键导出日志，
    /// 不用进设置找（闪退后连日志都看不到是明确痛点）。
    @State private var showCrashBanner = AppLog.crashedLastSession
    @State private var crashLogURL: URL?
    private var theme: PulseTheme { PulseTheme(rawValue: themeRaw) ?? .nexus }

    var body: some View {
        // 原生 TabView（完全按 Surge Panel Pro 全屏口径）：
        // 系统底栏 + tabItem 图标文字，选中色跟全局强调色。
        // 只渲染当前页内容防离屏重算卡顿：
        // 非当前页只留空占位，Store 发布不拖离屏页整树重算；
        // 状态都在 Store 里，切页不丢数据。
        TabView(selection: $tab) {
            tabPage(.surge) { SurgeControlView(store: surgeStore) }
            tabPage(.r2s) { R2SPageView() }
            tabPage(.tailscale) { TailscaleView() }
            tabPage(.mcp) { MCPCommandsView() }
            tabPage(.settings) { SettingsView() }
        }
        // 注：下滑最小化底栏 tabBarMinimizeBehavior(.onScrollDown)
        // 是 iOS 26 / Xcode 26 SDK 的 API；CI 在 macos-15-intel
        // （Xcode 16 / iOS 18 SDK），符号不存在，#available 守卫
        // 也过不了编译，故暂不挂。原生 TabView 底栏保留；
        // CI 升 Xcode 26 后在 TabView 上加回该修饰符即可。
        .environmentObject(store)
        .environmentObject(surgeStore)
        .onChange(of: tab) { AppLog.log("切页", $0.rawValue) }
        .environment(\.nexusTheme, theme)
        .tint(theme.accent)
        .preferredColorScheme((PulseAppearance(rawValue: appearanceRaw) ?? .system).scheme)
        .overlay(alignment: .top) {
            if showCrashBanner { crashBanner }
        }
        .onAppear {
            // 面包屑：首帧已渲染。日志停在「启动」没这行 =
            // 崩在首帧前；有这行没刷新行 = 崩在首次刷新。
            AppLog.log("启动", "首页首帧已渲染")
            if showCrashBanner { crashLogURL = AppLog.exportURL() }
        }
        .task {
            await store.refresh()
            if surgeStore.isConfigured, surgeStore.status == nil {
                await surgeStore.refresh()
            }
        }
    }

    private var crashBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(NexusPalette.statusOrange)
                .font(.system(size: 17, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text("上次可能闪退了").font(.subheadline.bold())
                Text("把运行日志导出发我，能定位崩在哪一步。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let crashLogURL {
                ShareLink(item: crashLogURL) {
                    Text("导出日志").font(.subheadline.bold())
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
            }
            Button {
                showCrashBanner = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .frame(width: PulseLayout.iconButtonSize,
                   height: PulseLayout.iconButtonSize)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .padding(.vertical, 6)
        .background(NexusPalette.statusOrange.opacity(0.14),
                    in: RoundedRectangle(
                        cornerRadius: PulseLayout.cardRadius,
                        style: .continuous))
        .padding(.horizontal, PulseLayout.page)
        .padding(.top, 8)
    }

    @ViewBuilder
    private func tabPage<Content: View>(
        _ page: PulseTab, @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            if tab == page {
                content()
            } else {
                Color.clear
            }
        }
        .tabItem {
            Label(page.rawValue,
                  systemImage: tab == page ? page.selectedIcon : page.icon)
        }
        .tag(page)
    }

}

/// R2S 页（nanopi-r2s 设备详情）。
/// 独立视图自己观察 ServerStore，数据变化只重算这一页。
struct R2SPageView: View {
    @EnvironmentObject var store: ServerStore

    /// R2S 设备：按预填地址/名称认，改过名也认地址。
    private var r2sServer: ServerNode? {
        store.servers.first {
            HomeNetwork.isR2S(host: $0.host, url: $0.url, name: $0.name)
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
                        + "Agent Token 已内置预填，不用填。",
                    actionTitle: "添加 nanopi-r2s") {
                        addR2S()
                    }
                    .padding(.horizontal, PulseLayout.page)
                    .padding(.vertical, PulseLayout.cardSpacing)
            }
            .pulsePage()
            .navigationTitle("R2S")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func addR2S() {
        var r2s = ServerNode(name: "nanopi-r2s")
        r2s.host = HomeNetwork.r2sLANHost
        r2s.kind = .customJSON
        r2s.url = HomeNetwork.r2sMetricsURL
        r2s.token = HomeNetwork.r2sAgentToken
        store.servers.insert(r2s, at: 0)
        Task { await store.refresh() }
    }
}

// MARK: - 服务器详情（全屏 push；头卡玻璃，其余平涂）

struct DetailView: View {
    @EnvironmentObject var store: ServerStore
    @Environment(\.nexusTheme) private var theme
    @State private var range: HistoryRange = .h1
    @State private var aggregation: ChartAggregation = .raw
    @State private var editing = false
    @State private var cachedHistory: [HistoryPoint] = []
    /// 图表摘要文案与历史一起在后台算好缓存：body 每轮刷新
    /// 不再 map + 排序算两遍 summary。
    @State private var cpuSummaryText: String?
    @State private var latencySummaryText: String?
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
                BrandHeader(
                    title: live.name,
                    statusText: metrics?.online == true ? "在线" : "离线",
                    statusColor: metrics?.online == true
                        ? NexusPalette.statusGreen : NexusPalette.statusRed,
                    subtitle: [live.region,
                               live.host.isEmpty
                                   ? URLCredentials.stripURLCredentials(live.url)
                                   : live.host]
                        .filter { !$0.isEmpty }.joined(separator: " · "),
                    trailing: metrics?.os,
                    // updatedAt 是非可选 Date：metrics?.updatedAt.map 会在
                    // 可选链内对 Date 调 map（Date 无 map）而编译红，
                    // 故对 metrics 本身 map。
                    trailingSubtitle: metrics.map {
                        "更新于 \($0.updatedAt.formatted(date: .omitted, time: .shortened))"
                    })
                header
                coreMetrics
                SectionHeader(title: "历史趋势", subtitle: "保留 30 天，范围越大自动聚合")
                rangePicker
                chartCard("CPU / 内存 / 磁盘 %", history: history) { points in
                    Chart(points) { point in
                        LineMark(x: .value("时间", point.date), y: .value("CPU", point.cpu))
                            .foregroundStyle(theme.accent)
                        LineMark(x: .value("时间", point.date), y: .value("内存", point.memory))
                            .foregroundStyle(theme.chartSecondary)
                        LineMark(x: .value("时间", point.date), y: .value("磁盘", point.disk))
                            .foregroundStyle(Color.secondary)
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 180)
                    .transaction { $0.animation = nil }
                    Text("强调色 CPU · 灰调内存 · 灰色磁盘")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let cpuSummaryText {
                        Text(cpuSummaryText)
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                chartCard("延迟 ms", history: history) { points in
                    Chart(points) { point in
                        LineMark(x: .value("时间", point.date),
                                 y: .value("延迟", point.latencyMs))
                            .foregroundStyle(theme.accent)
                        AreaMark(x: .value("时间", point.date),
                                 y: .value("延迟", point.latencyMs))
                            .foregroundStyle(theme.accent.opacity(0.12))
                    }
                    .frame(height: 120)
                    .transaction { $0.animation = nil }
                    if let latencySummaryText {
                        Text(latencySummaryText)
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                chartCard("负载 / Swap %", history: history) { points in
                    Chart(points) { point in
                        LineMark(x: .value("时间", point.date),
                                 y: .value("负载", point.load1))
                            .foregroundStyle(theme.accent)
                        LineMark(x: .value("时间", point.date),
                                 y: .value("Swap", point.swap))
                            .foregroundStyle(theme.chartSecondary)
                    }
                    .frame(height: 120)
                    .transaction { $0.animation = nil }
                    Text("强调色负载 · 灰调 Swap").font(.caption2).foregroundStyle(.secondary)
                }
                infoCard
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            .padding(.bottom, PulseLayout.tabBarClearance)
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
            EditView(server: live) { value in
                if let i = store.servers.firstIndex(where: { $0.id == value.id }) {
                    store.servers[i] = value
                }
                Task { await store.refresh() }
            }
        }
        .refreshable { await store.refresh() }
        .task(id: "\(pointCount)-\(range.rawValue)-\(aggregation.rawValue)") {
            let points = store.history[server.id] ?? []
            let r = range; let mode = aggregation
            let result = await Task.detached(priority: .userInitiated) {
                () -> (points: [HistoryPoint], cpu: String?, latency: String?) in
                let aggregated = HistoryStats.aggregate(r.filter(points), mode: mode)
                let cpu = HistoryStats.summary(aggregated.map(\.cpu)).map {
                    "CPU 最低 \(safeInt($0.min))% · 平均 \(safeInt($0.avg))% · P95 \(safeInt($0.p95))% · 最高 \(safeInt($0.max))%"
                }
                let latency = HistoryStats.summary(aggregated.map(\.latencyMs)).map {
                    "平均 \(safeInt($0.avg)) ms · P95 \(safeInt($0.p95)) ms · 最高 \(safeInt($0.max)) ms"
                }
                return (aggregated, cpu, latency)
            }.value
            // detached 不随 .task 取消：范围/聚合已切换时旧结果
            // 不能盖掉新结果。
            if !Task.isCancelled {
                cachedHistory = result.points
                cpuSummaryText = result.cpu
                latencySummaryText = result.latency
            }
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    // URL 可能夹 ?token=…，详情头同卡片口径剥凭据再显示。
                    Text([live.region,
                          live.host.isEmpty
                              ? URLCredentials.stripURLCredentials(live.url)
                              : live.host]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                StatusPill(online: metrics?.online == true).equatable()
            }
            if let saveError = store.saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.bold()).foregroundStyle(NexusPalette.statusRed)
                    .lineLimit(2)
            }
            if let metrics, !metrics.online, !metrics.message.isEmpty {
                Label(metrics.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(NexusPalette.statusRed).lineLimit(2)
            }
            HStack(spacing: 8) {
                RingGauge(title: "CPU", value: metrics?.cpu, size: 84)
                RingGauge(title: "Memory", value: metrics?.memory, size: 84)
                RingGauge(title: "Disk", value: metrics?.disk, size: 84)
            }
            Divider()
            HStack(spacing: 16) {
                FactItem(title: "延迟",
                         value: metrics?.latencyMs.map { "\(safeInt($0)) ms" } ?? "—")
                FactItem(title: "已运行", value: formatUptime(metrics?.uptime))
                FactItem(title: "更新",
                         value: metrics?.updatedAt.formatted(
                            date: .omitted, time: .shortened) ?? "—")
            }
        }
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }

    /// 核心指标一级网格：温度/负载/用量/连接/进程/Docker/速率，
    /// 不再埋在系统信息卡底部。累计流量按用户要求不展示。
    @ViewBuilder
    var coreMetrics: some View {
        let m = metrics
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "核心指标")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 12) {
                StatCard(icon: "thermometer.medium", iconColor: .orange,
                         title: "CPU 温度",
                         value: m?.cpuTemp.map {
                             String(format: "%.0f", $0) } ?? "—",
                         unit: m?.cpuTemp == nil ? nil : "°C",
                         subtitle: m?.cpuModel)
                StatCard(icon: "gauge.with.needle", iconColor: .purple,
                         title: "负载 1/5/15",
                         value: [m?.load1, m?.load5, m?.load15]
                             .map { $0.map { String(format: "%.2f", $0) }
                                 ?? "—" }
                             .joined(separator: " / "),
                         subtitle: m?.cpuCores.map { "\(safeInt($0)) 核" })
                StatCard(icon: "memorychip.fill", iconColor: .purple,
                         title: "内存用量",
                         value: usageText(m?.memUsed, m?.memTotal),
                         subtitle: "占用 " + pct(m?.memory))
                StatCard(icon: "internaldrive.fill", iconColor: .teal,
                         title: "磁盘用量",
                         value: usageText(m?.diskUsed, m?.diskTotal),
                         subtitle: "占用 " + pct(m?.disk))
                StatCard(icon: "arrow.left.arrow.right", iconColor: .gray,
                         title: "Swap",
                         value: pct(m?.swap),
                         subtitle: usageText(m?.swapUsed, m?.swapTotal))
                StatCard(icon: "link.circle.fill", iconColor: .orange,
                         title: "连接数",
                         value: m?.connections.map { "\(safeInt($0))" } ?? "—",
                         subtitle: "TCP 连接")
                StatCard(icon: "list.bullet.rectangle", iconColor: .blue,
                         title: "进程数",
                         value: m?.processCount.map { "\(safeInt($0))" } ?? "—")
                StatCard(icon: "shippingbox.fill", iconColor: .teal,
                         title: "Docker 容器",
                         value: m?.dockerContainers.map { "\(safeInt($0))" }
                             ?? "—",
                         unit: m?.dockerContainers == nil ? nil : "个")
                StatCard(icon: "arrow.down.circle.fill", iconColor: .blue,
                         title: "下行速率",
                         value: m?.netIn.map { bytes($0) } ?? "—",
                         unit: m?.netIn == nil ? nil : "/s",
                         subtitle: "全部物理接口")
                StatCard(icon: "arrow.up.circle.fill", iconColor: .green,
                         title: "上行速率",
                         value: m?.netOut.map { bytes($0) } ?? "—",
                         unit: m?.netOut == nil ? nil : "/s",
                         subtitle: "全部物理接口")
                if let gpuPercent = m?.gpuPercent {
                    StatCard(icon: "cpu.fill", iconColor: .purple,
                             title: "GPU 占用", value: pct(gpuPercent),
                             subtitle: m?.gpu)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        }
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }

    @ViewBuilder
    func chartCard<Content: View>(_ title: String, history: [HistoryPoint],
                                  @ViewBuilder content: @escaping ([HistoryPoint]) -> Content)
        -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold))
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

    /// 服务器信息只留身份信息；指标类已在核心指标网格展示，
    /// 不再整卡重复一遍（旧版同一数字一页出现三次）。
    var infoCard: some View {
        let m = metrics
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "服务器信息").padding(.bottom, 4)
            InfoRow(label: "状态", value: m?.online == true ? "在线" : "离线")
            InfoRow(label: "系统", value: (m?.os.isEmpty == false ? m?.os : nil) ?? "—")
            if let m, !m.hostname.isEmpty { InfoRow(label: "主机名", value: m.hostname) }
            if let m, !m.cpuModel.isEmpty {
                InfoRow(label: "CPU",
                        value: m.cpuModel + (m.cpuCores.map { " · \(safeInt($0)) 核" } ?? ""))
            } else if let cores = m?.cpuCores {
                InfoRow(label: "CPU 核数", value: "\(safeInt(cores)) 核")
            }
            if let m, !m.kernel.isEmpty { InfoRow(label: "内核", value: m.kernel) }
            if let m, !m.arch.isEmpty { InfoRow(label: "架构", value: m.arch) }
            if let m, !m.virtualization.isEmpty {
                InfoRow(label: "虚拟化", value: m.virtualization)
            }
            if let m, !m.gpu.isEmpty { InfoRow(label: "GPU", value: m.gpu) }
            if !live.region.isEmpty { InfoRow(label: "地区", value: live.region) }
            if let m, !m.message.isEmpty { InfoRow(label: "信息", value: m.message) }
        }
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }
}

// MARK: - 添加 / 编辑设备（全屏 cover，标题与入口一致）

struct EditView: View {
    @Environment(\.dismiss) var dismiss
    @State var server: ServerNode
    @State private var testing = false
    @State private var testResult = ""
    let save: (ServerNode) -> Void

    var body: some View {
        // 校验只算一次：旧版 body 里访问四遍，每遍都重拼 URL 校验，
        // 打字每键一轮。
        let issues = server.validationIssues
        return NavigationStack {
            Form {
                if !issues.isEmpty {
                    Section {
                        ForEach(issues, id: \.self) { issue in
                            Label(issue, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(NexusPalette.statusOrange).font(.footnote)
                        }
                    }
                }
                Section("基本信息") {
                    TextField("名称", text: $server.name)
                    TextField("主机 / IP", text: $server.host)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("地区（如 JP / US / 香港）", text: $server.region)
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
                       let built = try? ProbeURL.build(server),
                       !CredentialSafety.allowsCredential(built) {
                        Text("公网明文 http 不会发送 Token（会被拦截）；请改用 https，或只在局域网/tailnet 内用 http。")
                            .foregroundStyle(NexusPalette.statusOrange)
                    } else if !server.token.isEmpty,
                              let built = try? ProbeURL.build(server),
                              CredentialSafety.isPlaintextLAN(built) {
                        Text("局域网 http 会明文发送 Token，同网段设备可嗅探。R2S 内置 Token 已预填可改；改了须与服务端 Agent 的 Token 一致。")
                            .foregroundStyle(NexusPalette.statusOrange)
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
                                ? "连接成功\(m.latencyMs.map { "，延迟 \(safeInt($0)) ms" } ?? "")\(m.cpu.map { "，CPU \(safeInt($0))%" } ?? "")"
                                : "连接失败：\(m.message.isEmpty ? "离线" : m.message)"
                            testing = false
                        }
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                    .disabled(testing || !issues.isEmpty)
                    if !testResult.isEmpty {
                        Text(testResult).font(.footnote)
                            .foregroundStyle(testResult.hasPrefix("连接成功") ? NexusPalette.statusGreen : NexusPalette.statusRed)
                    }
                }
            }
            .pulsePage()
            .navigationTitle("编辑设备")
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
                    // URL 夹带的凭据抽进 Token 字段（存钥匙串），
                    // URL 本身剥干净，不明文落盘。
                    var cleaned = server
                    let extracted = URLCredentials.extract(from: cleaned.url)
                    cleaned.url = extracted.cleaned
                    if cleaned.token.isEmpty, let urlToken = extracted.token {
                        cleaned.token = urlToken
                    }
                    save(cleaned)
                    dismiss()
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(!issues.isEmpty)
                .padding(.horizontal, PulseLayout.page)
                .padding(.vertical, 8)
                .background(NexusPalette.pageBackground)
            }
        }
    }
}

// MARK: - 设置（通用只留外观/强调色并折叠；关于只留版本号）

struct SettingsView: View {
    @State private var appearanceExpanded = false
    @State private var showingLog = false
    /// 导出文件只在出现/关日志页时生成：body 里直接调
    /// exportURL() 会每轮渲染都读整份日志写临时文件。
    @State private var logExportURL: URL?
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.nexus.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PulseLayout.cardSpacing) {
                BrandHeader(title: "设置",
                            subtitle: "外观、强调色与运行日志")
                SectionHeader(title: "通用")
                generalCard
                SectionHeader(title: "运行日志", subtitle: "闪退/连不上时导出发我定位")
                logCard
                SectionHeader(title: "关于")
                aboutCard
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            .padding(.bottom, PulseLayout.tabBarClearance)
        }
        .pulsePage()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var generalCard: some View {
        DisclosureGroup(isExpanded: $appearanceExpanded) {
            VStack(alignment: .leading, spacing: 0) {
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
                VStack(alignment: .leading, spacing: 8) {
                    Text("强调色").font(.body)
                    // 7 色点 ×44 命中区一行放不下（卡内约 366pt），
                    // 标签单独一行、色点 7 列网格均分，不溢出不重叠。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7),
                              spacing: 4) {
                        ForEach(PulseTheme.allCases) { theme in
                            Button {
                                themeRaw = theme.rawValue
                            } label: {
                                Circle()
                                    .fill(theme.swatch)
                                    .frame(width: 26, height: 26)
                                    .overlay {
                                        if themeRaw == theme.rawValue {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11,
                                                              weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .overlay(Circle().stroke(
                                        themeRaw == theme.rawValue
                                            ? Color.primary : Color.clear,
                                        lineWidth: 2))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("强调色 \(theme.rawValue)")
                            .accessibilityAddTraits(themeRaw == theme.rawValue
                                ? [.isButton, .isSelected] : [.isButton])
                        }
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 8) {
                Text("外观与强调色").font(.body)
                Spacer()
                Text("\(appearanceRaw) · \(themeRaw)").font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: PulseLayout.iconButtonSize)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }

    private var logCard: some View {
        VStack(spacing: 0) {
            Button {
                showingLog = true
            } label: {
                HStack(spacing: 8) {
                    Text("查看运行日志").font(.body)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.bold()).foregroundStyle(.secondary)
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
            ShareLink(item: logExportURL ?? AppLog.exportURL()) {
                HStack(spacing: 8) {
                    Text("导出日志").font(.body)
                    Spacer()
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
        .onAppear { logExportURL = AppLog.exportURL() }
        .fullScreenCover(isPresented: $showingLog,
                         onDismiss: { logExportURL = AppLog.exportURL() }) {
            LogView()
        }
    }

    private var aboutCard: some View {
        InfoRow(label: "版本", value: versionText)
            .padding(.horizontal, PulseLayout.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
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


/// 运行日志查看：等宽字体、最新在底部、可选中复制；
/// 导出走系统分享，清空需确认。日志已脱敏，无凭据。
struct LogView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var confirmingClear = false
    @State private var exportFile: URL?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(text.isEmpty ? "暂无日志" : text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PulseLayout.page)
                        .id("logEnd")
                }
                .pulsePage()
                .onAppear {
                    text = AppLog.readAll()
                    exportFile = AppLog.exportURL()
                    proxy.scrollTo("logEnd", anchor: .bottom)
                }
            }
            .navigationTitle("运行日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .frame(minWidth: PulseLayout.iconButtonSize,
                               minHeight: PulseLayout.iconButtonSize)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: exportFile ?? AppLog.exportURL()) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出日志")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        confirmingClear = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("清空日志")
                }
            }
            .confirmationDialog("清空运行日志？",
                                isPresented: $confirmingClear,
                                titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    AppLog.clear()
                    text = ""
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}


