import SwiftUI
import Charts
import UIKit
import UserNotifications

/// 本地主题：强调色 + 深浅色，设置页可换。
enum PulseTheme: String, CaseIterable, Identifiable {
    case emerald = "翡翠绿", ocean = "海洋蓝", violet = "紫罗兰", sunset = "落日橙", rose = "樱花粉", graphite = "石墨灰"
    var id: String { rawValue }
    var color: Color {
        switch self {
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

struct ContentView: View {
    @EnvironmentObject var store: ServerStore
    @State private var editing: ServerNode?
    @State private var adding = false
    @State private var query = ""
    @State private var deleting: ServerNode?
    @AppStorage("serverSort") private var sortRaw = ServerSort.name.rawValue
    @AppStorage("serverViewMode") private var viewModeRaw = ServerViewMode.card.rawValue
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.emerald.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue
    @State private var groupFilter = "全部"
    var viewMode: ServerViewMode { ServerViewMode(rawValue: viewModeRaw) ?? .card }

    var sort: ServerSort { ServerSort(rawValue: sortRaw) ?? .name }
    var groups: [ServerGroup] { ServerGrouping.groups(list) }
    var list: [ServerNode] {
        sort.sorted(store.siteServers.filter {
            (groupFilter == "全部" || ($0.group.isEmpty ? "默认" : $0.group) == groupFilter)
                && (ServerSearch.matches($0, query: query)
                    || (store.metrics[$0.id]?.os.localizedCaseInsensitiveContains(query) == true && !query.isEmpty)
                    || (store.metrics[$0.id]?.cpuModel.localizedCaseInsensitiveContains(query) == true && !query.isEmpty))
        }, metrics: store.metrics)
    }
    var groupNames: [String] { ServerGrouping.groups(store.siteServers).map(\.name) }

    var body: some View {
        TabView {
            NavigationStack { serverList }
                .tabItem { Label("指标", systemImage: "gauge.with.dots.needle.67percent") }
            NavigationStack { TerminalTabView() }
                .tabItem { Label("终端", systemImage: "terminal") }
            NavigationStack { RemoteFilesView() }
                .tabItem { Label("文件", systemImage: "folder") }
            NavigationStack { DockerView() }
                .tabItem { Label("容器", systemImage: "shippingbox") }
            NavigationStack { MoreView() }
                .tabItem { Label("更多", systemImage: "ellipsis.circle") }
        }
        .fullScreenCover(isPresented: $adding) {
            EditView(server: newServer()) { store.servers.append($0); store.scheduleExpiryReminders() }
        }
        .fullScreenCover(item: $editing) { s in
            EditView(server: s) { v in
                if let i = store.servers.firstIndex(where: { $0.id == v.id }) { store.servers[i] = v }
                store.scheduleExpiryReminders()
            }
        }
        .tint((PulseTheme(rawValue: themeRaw) ?? .emerald).color)
        .preferredColorScheme((PulseAppearance(rawValue: appearanceRaw) ?? .system).scheme)
        .task { await store.refresh() }
    }

    func newServer() -> ServerNode {
        var s = ServerNode(name: "新服务器")
        s.siteID = store.currentSite?.id
        return s
    }

    var serverList: some View {
        ScrollView {
            VStack(spacing: PulseLayout.cardSpacing) {
                sitePicker
                summary
                groupChips
                if store.siteServers.isEmpty {
                    empty
                } else if list.isEmpty {
                    noResults
                } else if viewMode == .grid {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(list) { s in serverRow(s, compact: true) }
                    }
                } else if viewMode == .table {
                    tableHeader
                    ForEach(list) { s in tableRow(s) }
                } else if sort == .name && groupFilter == "全部" {
                    ForEach(groups) { group in
                        if groups.count > 1 {
                            SectionHeader(title: group.name, trailing: "\(group.servers.count) 台")
                        }
                        ForEach(group.servers) { s in serverRow(s) }
                    }
                } else {
                    ForEach(list) { s in serverRow(s) }
                }
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("指标")
        .searchable(text: $query, prompt: "搜索服务器")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus.circle.fill").font(.title3) }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("视图", selection: $viewModeRaw) {
                        ForEach(ServerViewMode.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0.rawValue) }
                    }
                } label: { Image(systemName: viewMode.icon) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("排序", selection: $sortRaw) {
                        ForEach(ServerSort.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
        }
        .confirmationDialog("删除这台服务器？", isPresented: Binding(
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
        .onChange(of: groupNames) { names in
            // 分组被改名/删除后筛选还停在旧分组，列表会空着且芯片也选不回来。
            if groupFilter != "全部" && !names.contains(groupFilter) { groupFilter = "全部" }
        }
    }

    var groupChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(["全部"] + groupNames, id: \.self) { name in
                    Button(name) { groupFilter = name }
                        .font(.subheadline.bold())
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .foregroundStyle(groupFilter == name ? Color.white : Color.primary)
                        .background(groupFilter == name
                            ? (PulseTheme(rawValue: themeRaw) ?? .emerald).color
                            : Color(.secondarySystemGroupedBackground), in: Capsule())
                }
            }
        }
    }
    var tableHeader: some View {
        HStack {
            Text("服务器").frame(maxWidth: .infinity, alignment: .leading)
            Text("CPU").frame(width: 48); Text("内存").frame(width: 48)
            Text("网络").frame(width: 86); Text("到期").frame(width: 62)
        }.font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 4)
    }
    func tableRow(_ s: ServerNode) -> some View {
        let m = store.metrics[s.id]
        return NavigationLink { DetailView(server: s) } label: {
            HStack {
                Circle().fill(m?.online == true ? Color.green : Color.red).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name).bold().lineLimit(1)
                    Text([s.region, s.group].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(pct(m?.cpu)).frame(width: 48)
                Text(pct(m?.memory)).frame(width: 48)
                Text(rate(m?.netIn)).frame(width: 86).lineLimit(1)
                Text(expiryText(s) ?? "—").frame(width: 62).lineLimit(1)
            }.font(.caption).padding(.vertical, 10).padding(.horizontal, 12).glass()
        }.buttonStyle(.plain)
        .contextMenu {
            Button("编辑") { editing = s }
            Button("复制服务器") { store.duplicateServer(s) }
            Button("删除", role: .destructive) { deleting = s }
        }
    }
    func serverRow(_ s: ServerNode, compact: Bool = false) -> some View {
        NavigationLink { DetailView(server: s) } label: {
            ServerCard(server: s, metrics: store.metrics[s.id], compact: compact)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("编辑") { editing = s }
            Button("复制服务器") { store.duplicateServer(s) }
            Button("删除", role: .destructive) { deleting = s }
        }
    }

    var sitePicker: some View {
        HStack {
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
        .padding(.horizontal, 4)
    }

    /// NeoServer 式总览：所有服务器 + 三环 + Network/I/O 曲线。
    var summary: some View {
        let ms = store.siteServers.compactMap { store.metrics[$0.id] }.filter(\.online)
        func avg(_ key: KeyPath<Metrics, Double?>) -> Double? {
            let v = ms.compactMap { $0[keyPath: key] }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        let totalIn = ms.compactMap(\.netIn).reduce(0, +)
        let totalOut = ms.compactMap(\.netOut).reduce(0, +)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("所有服务器").font(.title3.bold())
                    Text(store.refreshing ? "刷新中…"
                         : "\(store.onlineCount)/\(store.siteServers.count) 在线 · 每 \(Int(store.intervalSec)) 秒刷新"
                           + (store.lastRefreshAt.map { " · \($0.formatted(date: .omitted, time: .standard))" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(online: store.onlineCount > 0)
            }
            HStack(spacing: 8) {
                RingGauge(title: "CPU", value: avg(\.cpu))
                RingGauge(title: "Memory", value: avg(\.memory))
                RingGauge(title: "Disk", value: avg(\.disk))
            }
            Divider()
            HStack {
                Text("Network / I/O").font(.subheadline.bold())
                Spacer()
                Label(rate(totalIn), systemImage: "arrow.down")
                Label(rate(totalOut), systemImage: "arrow.up")
            }
            .font(.caption).foregroundStyle(.secondary)
            networkChart
            HStack(spacing: 8) {
                statTile("离线", "\(store.siteServers.count - store.onlineCount) 台")
                statTile("分组", "\(groupNames.count) 组")
                statTile("累计流量", ms.isEmpty ? "—" : bytes(ms.compactMap(\.trafficTotal).reduce(0, +)))
                statTile("即将到期", "\(store.siteServers.filter { let d = $0.daysToExpiry ?? 999; return d >= 0 && d <= $0.expiryRemindDays }.count) 台")
            }
        }
        .padding(PulseLayout.cardPadding).heroGlass()
    }

    /// 全站网络曲线：先把每台同一分钟的多个采样取平均，再跨台求和。
    /// 直接把每分钟所有点相加会按刷新频率放大（5 秒刷新 = 放大 12 倍）。
    var networkChart: some View {
        let cutoff = Date().addingTimeInterval(-3600)
        var perServer: [Date: [UUID: (inSum: Double, outSum: Double, count: Double)]] = [:]
        for server in store.siteServers {
            for point in store.history[server.id] ?? [] where point.date >= cutoff {
                let minute = Calendar.current.dateInterval(of: .minute, for: point.date)?.start ?? point.date
                var bucket = perServer[minute]?[server.id] ?? (0, 0, 0)
                bucket.inSum += point.netIn
                bucket.outSum += point.netOut
                bucket.count += 1
                perServer[minute, default: [:]][server.id] = bucket
            }
        }
        let points: [(key: Date, value: (inRate: Double, outRate: Double))] =
            perServer.map { minute, servers in
                (key: minute, value: (
                    inRate: servers.values.reduce(0) { $0 + $1.inSum / max($1.count, 1) },
                    outRate: servers.values.reduce(0) { $0 + $1.outSum / max($1.count, 1) }))
            }.sorted { $0.key < $1.key }
        return Group {
            if points.count < 2 {
                Text("刷新两次后显示 Network 曲线")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                Chart {
                    ForEach(points, id: \.key) { date, value in
                        LineMark(x: .value("时间", date), y: .value("下行", value.inRate / 1048576))
                            .foregroundStyle(.green).interpolationMethod(.catmullRom)
                        AreaMark(x: .value("时间", date), y: .value("下行", value.inRate / 1048576))
                            .foregroundStyle(.green.opacity(0.14)).interpolationMethod(.catmullRom)
                        LineMark(x: .value("时间", date), y: .value("上行", value.outRate / 1048576))
                            .foregroundStyle(.blue).interpolationMethod(.catmullRom)
                    }
                }
                .chartYAxisLabel("MB/s")
                .frame(height: 110)
            }
        }
    }

    func statTile(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: PulseLayout.insetRadius))
    }

    var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "server.rack").font(.largeTitle)
            Text("本站还没有服务器").bold()
            Text("点右上角 + 添加。只用自己的连接：自建 Agent、HTTP 探活、TCP 探活。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("添加服务器") { adding = true }.buttonStyle(.borderedProminent)
        }
        .padding().glass()
    }

    var noResults: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.largeTitle)
            Text("没搜到「\(query)」").bold()
            Text("可按名称、主机、分组、URL、类型搜，多个词用空格分开。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("清除搜索") { query = "" }.buttonStyle(.bordered)
        }
        .padding().glass()
    }
}

struct ServerCard: View {
    let server: ServerNode
    let metrics: Metrics?
    var compact = false

    var subtitle: String {
        [server.region, server.host.isEmpty ? server.url : server.host, metrics?.os ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(server.name).font(.headline).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                StatusPill(online: metrics?.online == true)
            }
            if let text = expiryText(server), let days = server.daysToExpiry, days <= server.expiryRemindDays {
                Label(text, systemImage: "calendar.badge.exclamationmark")
                    .font(.caption2.bold()).foregroundStyle(days < 0 ? .red : .orange)
            }
            if let m = metrics, !m.online, !m.message.isEmpty {
                Label(m.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            HStack(spacing: compact ? 4 : 8) {
                // 网格半宽卡内宽约 130pt，三环必须小一号才不溢出裁切。
                RingGauge(title: "CPU", value: metrics?.cpu, size: compact ? 40 : 68)
                RingGauge(title: "Memory", value: metrics?.memory, size: compact ? 40 : 68)
                RingGauge(title: "Disk", value: metrics?.disk, size: compact ? 40 : 68)
            }
            .padding(.vertical, 4)
            HStack(spacing: 14) {
                Label(rate(metrics?.netIn), systemImage: "arrow.down")
                Label(rate(metrics?.netOut), systemImage: "arrow.up")
                Spacer()
                if let l = metrics?.latencyMs {
                    Text("\(Int(l)) ms").monospacedDigit()
                }
                if !compact {
                    Text("负载 \(metrics?.load1.map { String(format: "%.2f", $0) } ?? "—")")
                        .monospacedDigit()
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if !compact {
                HStack(spacing: 14) {
                    Label(bytes(metrics?.trafficIn), systemImage: "arrow.down.circle")
                    Label(bytes(metrics?.trafficOut), systemImage: "arrow.up.circle")
                    Spacer()
                    if let price = server.priceText { Label(price, systemImage: "creditcard") }
                    Text("运行 \(formatUptime(metrics?.uptime))")
                }
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }
}

struct DetailView: View {
    @EnvironmentObject var store: ServerStore
    @State private var csvURL: URL?
    @State private var range: HistoryRange = .h1
    @State private var aggregation: ChartAggregation = .raw
    let server: ServerNode
    var m: Metrics? { store.metrics[server.id] }
    var live: ServerNode { store.servers.first { $0.id == server.id } ?? server }

    var body: some View {
        ScrollView {
            VStack(spacing: PulseLayout.cardSpacing) {
                ServerCard(server: live, metrics: m)
                NavigationLink { SSHView(server: live) } label: {
                    HStack {
                        Image(systemName: "terminal.fill")
                        VStack(alignment: .leading) {
                            Text("SSH 终端").bold()
                            Text(live.sshCommand).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .padding().glass()
                }
                .buttonStyle(.plain)
                historyExportCard
                rangePicker
                chart("CPU / 内存 / 磁盘 %", rangedHistory)
                netChart(rangedHistory)
                latencyChart(rangedHistory)
                loadChart(rangedHistory)
                infoCard
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle(server.name)
        .refreshable { await store.refresh() }
        .onAppear { csvURL = store.exportHistoryCSVFile(server: live) }
        .onChange(of: store.history[server.id]?.count ?? 0) { _ in
            csvURL = store.exportHistoryCSVFile(server: live)
        }
    }

    var rangedHistory: [HistoryPoint] {
        HistoryStats.aggregate(range.filter(store.history[server.id] ?? []), mode: aggregation)
    }
    var rangePicker: some View {
        VStack(spacing: 10) {
            Picker("时间范围", selection: $range) {
                ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("聚合", selection: $aggregation) {
                ForEach(ChartAggregation.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Text("历史保留 30 天；范围越大自动聚合，避免曲线卡顿。")
                .font(.caption2).foregroundStyle(.secondary)
        }.padding().glass()
    }
    var historyExportCard: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("历史数据").bold()
                Text("\(store.history[server.id]?.count ?? 0) 个点 · 保留 30 天")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let csvURL {
                ShareLink(item: csvURL) {
                    Label("导出 CSV", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            } else {
                Text("暂无历史").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding().glass()
    }

    var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("状态", m?.online == true ? "在线" : "离线")
            row("负载", [m?.load1, m?.load5, m?.load15].map { $0.map { String(format: "%.2f", $0) } ?? "—" }.joined(separator: " / "))
            row("系统", m?.os.isEmpty == false ? m!.os : "—")
            if let m, !m.hostname.isEmpty { row("主机名", m.hostname) }
            if let m, !m.cpuModel.isEmpty {
                row("CPU", m.cpuModel + (m.cpuCores.map { " · \(Int($0)) 核" } ?? ""))
            } else if let cores = m?.cpuCores { row("CPU 核数", "\(Int(cores)) 核") }
            if let m, !m.kernel.isEmpty { row("内核", m.kernel) }
            if let m, !m.arch.isEmpty { row("架构", m.arch) }
            if let m, !m.virtualization.isEmpty { row("虚拟化", m.virtualization) }
            if let m, !m.gpu.isEmpty { row("GPU", m.gpu) }
            if let used = m?.memUsed, let total = m?.memTotal {
                row("内存用量", "\(bytes(used)) / \(bytes(total))")
            }
            if let used = m?.diskUsed, let total = m?.diskTotal {
                row("磁盘用量", "\(bytes(used)) / \(bytes(total))")
            }
            if let used = m?.swapUsed, let total = m?.swapTotal, total > 0 {
                row("Swap 用量", "\(bytes(used)) / \(bytes(total))")
            }
            if let conn = m?.connections { row("连接数", "\(Int(conn))") }
            if let temp = m?.cpuTemp { row("CPU 温度", String(format: "%.0f°C", temp)) }
            if let gpuPct = m?.gpuPercent { row("GPU 占用", pct(gpuPct)) }
            if let docker = m?.dockerContainers { row("Docker 容器", "\(Int(docker)) 个") }
            if !live.region.isEmpty { row("地区", live.region) }
            if let price = live.priceText {
                row("价格", price + (live.monthlyCost.map { " · 月均 \(live.currency) \(String(format: "%.2f", $0))" } ?? ""))
            }
            row("运行时间", formatUptime(m?.uptime))
            row("流量", bytes(m?.trafficIn) + " ↓ / " + bytes(m?.trafficOut) + " ↑")
            if live.trafficQuotaGB > 0 {
                row("流量配额", "\(bytes(m?.trafficTotal)) / \(Int(live.trafficQuotaGB)) GB · 每月 \(live.trafficResetDay) 日重置")
            }
            row("到期", expiryText(live) ?? "未设置")
            row("Swap", pct(m?.swap))
            row("进程数", m?.processCount.map { "\(Int($0))" } ?? "—")
            row("延迟", m?.latencyMs.map { "\(Int($0)) ms" } ?? "—")
            row("信息", m?.message.isEmpty == false ? m!.message : "—")
            row("更新", m?.updatedAt.formatted(date: .omitted, time: .standard) ?? "—")
        }
        .padding().glass()
    }

    func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a).foregroundStyle(.secondary); Spacer(); Text(b) }
    }

    func chart(_ title: String, _ h: [HistoryPoint]) -> some View {
        VStack(alignment: .leading) {
            Text(title).bold()
            if h.count < 2 {
                Text("刷新两次后显示曲线").foregroundStyle(.secondary).font(.caption)
            } else {
                Chart {
                    ForEach(h) { p in
                        LineMark(x: .value("时间", p.date), y: .value("CPU", p.cpu)).foregroundStyle(.green)
                        LineMark(x: .value("时间", p.date), y: .value("内存", p.memory)).foregroundStyle(.blue)
                        LineMark(x: .value("时间", p.date), y: .value("磁盘", p.disk)).foregroundStyle(.orange)
                    }
                }
                .chartYScale(domain: 0...100).frame(height: 180)
                if let s = HistoryStats.summary(h.map(\.cpu)) {
                    Text("CPU 最低 \(Int(s.min))% · 平均 \(Int(s.avg))% · P95 \(Int(s.p95))% · 最高 \(Int(s.max))%")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding().glass()
    }
}

extension DetailView {
    func netChart(_ h: [HistoryPoint]) -> some View {
        VStack(alignment: .leading) {
            Text("网络速率 MB/s").bold()
            if h.count < 2 {
                Text("刷新两次后显示曲线").foregroundStyle(.secondary).font(.caption)
            } else {
                Chart {
                    ForEach(h) { p in
                        LineMark(x: .value("时间", p.date), y: .value("下行", p.netIn / 1048576))
                            .foregroundStyle(.green)
                        LineMark(x: .value("时间", p.date), y: .value("上行", p.netOut / 1048576))
                            .foregroundStyle(.blue)
                    }
                }
                .frame(height: 140)
                Text("绿下行 · 蓝上行").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding().glass()
    }
    func latencyChart(_ h: [HistoryPoint]) -> some View {
        VStack(alignment: .leading) {
            Text("延迟 ms").bold()
            if h.count < 2 { Text("刷新两次后显示曲线").foregroundStyle(.secondary).font(.caption) }
            else {
                Chart { ForEach(h) { p in
                    LineMark(x: .value("时间", p.date), y: .value("延迟", p.latencyMs)).foregroundStyle(.purple)
                    AreaMark(x: .value("时间", p.date), y: .value("延迟", p.latencyMs))
                        .foregroundStyle(.purple.opacity(0.15))
                } }.frame(height: 120)
                if let s = HistoryStats.summary(h.map(\.latencyMs)) {
                    Text("平均 \(Int(s.avg)) ms · P95 \(Int(s.p95)) ms · 最高 \(Int(s.max)) ms")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }.padding().glass()
    }
    func loadChart(_ h: [HistoryPoint]) -> some View {
        VStack(alignment: .leading) {
            Text("负载 / Swap %").bold()
            if h.count < 2 { Text("刷新两次后显示曲线").foregroundStyle(.secondary).font(.caption) }
            else {
                Chart { ForEach(h) { p in
                    LineMark(x: .value("时间", p.date), y: .value("负载", p.load1)).foregroundStyle(.orange)
                    LineMark(x: .value("时间", p.date), y: .value("Swap", p.swap)).foregroundStyle(.pink)
                } }.frame(height: 120)
                Text("橙负载 · 粉 Swap").font(.caption2).foregroundStyle(.secondary)
            }
        }.padding().glass()
    }
}

struct EditView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var store: ServerStore
    @State var server: ServerNode
    @State private var hasExpiry = false
    @State private var expiry = Date()
    let save: (ServerNode) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称", text: $server.name)
                    TextField("主机 / IP", text: $server.host).autocapitalization(.none)
                    TextField("分组", text: $server.group)
                    TextField("地区（如 JP / US / 香港）", text: $server.region)
                    TextField("标签（逗号分隔）", text: $server.tags)
                    Picker("站点", selection: Binding(
                        get: { server.siteID ?? store.sites.first?.id ?? UUID() },
                        set: { server.siteID = $0 }
                    )) {
                        ForEach(store.sites) { site in Text(site.name).tag(site.id) }
                    }
                    Picker("类型", selection: $server.kind) {
                        ForEach(ProbeKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("接口") {
                    if server.kind == .tcpPing {
                        Stepper("TCP 端口 \(server.port)", value: $server.port, in: 1...65535)
                    } else {
                        TextField(server.kind == .customJSON
                                  ? "Agent URL（如 http://服务器:9100/metrics，只填主机也可）"
                                  : "探活 URL", text: $server.url).autocapitalization(.none)
                        SecureField("Token / API Key（可选）", text: $server.token)
                    }
                }
                Section("SSH") {
                    TextField("用户名", text: $server.sshUser).autocapitalization(.none)
                    Stepper("SSH 端口 \(server.sshPort)", value: $server.sshPort, in: 1...65535)
                }
                Section("到期与流量") {
                    Toggle("设置到期日", isOn: $hasExpiry)
                    if hasExpiry {
                        DatePicker("到期日", selection: $expiry, displayedComponents: .date)
                        Stepper("提前 \(server.expiryRemindDays) 天提醒", value: $server.expiryRemindDays, in: 0...90)
                    }
                    Stepper("流量配额 \(Int(server.trafficQuotaGB)) GB（0 不限）",
                            value: $server.trafficQuotaGB, in: 0...100000, step: 100)
                    Stepper("每月 \(server.trafficResetDay) 日重置", value: $server.trafficResetDay, in: 1...28)
                    HStack {
                        Text("续费价格")
                        TextField("0", value: $server.price, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        TextField("币种", text: $server.currency).frame(width: 64)
                            .autocapitalization(.allCharacters)
                    }
                    Picker("账期", selection: $server.billingCycleDays) {
                        Text("每月").tag(30); Text("每季").tag(90)
                        Text("半年").tag(180); Text("每年").tag(365); Text("两年").tag(730)
                    }
                }
                Section("告警") {
                    Toggle("开启告警", isOn: $server.alertsEnabled)
                    Stepper("CPU > \(Int(server.cpuAlert))%", value: $server.cpuAlert, in: 50...100, step: 5)
                    Stepper("内存 > \(Int(server.memAlert))%", value: $server.memAlert, in: 50...100, step: 5)
                    Stepper("磁盘 > \(Int(server.diskAlert))%", value: $server.diskAlert, in: 50...100, step: 5)
                    Stepper(server.swapAlert > 0 ? "Swap > \(Int(server.swapAlert))%" : "Swap 告警：关",
                            value: $server.swapAlert, in: 0...100, step: 5)
                    Stepper(server.loadAlert > 0
                            ? "负载 > \(String(format: "%.1f", server.loadAlert))"
                            : "负载告警：关",
                            value: $server.loadAlert, in: 0...64, step: 0.5)
                    Stepper(server.latencyAlertMs > 0 ? "延迟 > \(server.latencyAlertMs) ms" : "延迟告警：关",
                            value: $server.latencyAlertMs, in: 0...5000, step: 100)
                }
                if !server.validationIssues.isEmpty {
                    Section {
                        ForEach(server.validationIssues, id: \.self) { issue in
                            Label(issue, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.footnote)
                        }
                    }
                }
            }
            .pulsePage()
            .navigationTitle("编辑服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        server.expiryDate = hasExpiry ? expiry : nil
                        save(server)
                        dismiss()
                    }
                    .disabled(!server.validationIssues.isEmpty)
                }
            }
            .onAppear {
                hasExpiry = server.expiryDate != nil
                expiry = server.expiryDate ?? Date()
            }
        }
    }
}

struct AlertsView: View {
    @EnvironmentObject var store: ServerStore

    var expiring: [ServerNode] {
        store.servers.filter { $0.daysToExpiry != nil }
            .sorted { ($0.daysToExpiry ?? 9999) < ($1.daysToExpiry ?? 9999) }
    }

    var currentIssues: [(server: ServerNode, messages: [String])] {
        store.servers.compactMap { s in
            guard let m = store.metrics[s.id] else { return nil }
            let msgs = AlertEngine.messages(server: s, metrics: m)
            return msgs.isEmpty ? nil : (server: s, messages: msgs)
        }
    }

    var body: some View {
        List {
            Section("当前问题") {
                if store.servers.isEmpty {
                    Text("还没有服务器，先去「指标」页添加").foregroundStyle(.secondary)
                } else if currentIssues.isEmpty {
                    Label("一切正常", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                ForEach(currentIssues, id: \.server.id) { item in
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        VStack(alignment: .leading) {
                            Text(item.server.name)
                            Text(item.messages.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("到期提醒") {
                if expiring.isEmpty {
                    Text("还没有设置到期日的服务器").foregroundStyle(.secondary)
                }
                ForEach(expiring) { s in
                    HStack {
                        Image(systemName: "calendar.badge.clock")
                            .foregroundStyle((s.daysToExpiry ?? 99) < 0 ? .red : (s.daysToExpiry ?? 99) <= s.expiryRemindDays ? .orange : .secondary)
                        VStack(alignment: .leading) {
                            Text(s.name)
                            Text(s.expiryDate?.formatted(date: .abbreviated, time: .omitted) ?? "")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(expiryText(s) ?? "").font(.caption.bold())
                    }
                }
            }
            Section("防抖") {
                Text("连续命中 \(store.alertConfirmCount) 次才发告警通知，恢复也要连续 \(store.alertConfirmCount) 次，避免抖动刷屏。在「设置」里可改次数。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("阈值告警") {
                ForEach(store.servers) { s in
                    HStack {
                        Image(systemName: store.metrics[s.id]?.online == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(store.metrics[s.id]?.online == true ? .green : .red)
                        VStack(alignment: .leading) {
                            Text(s.name)
                            Text(thresholdText(s))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(s.alertsEnabled ? "开" : "关").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .pulsePage()
        .navigationTitle("告警")
    }

    func thresholdText(_ s: ServerNode) -> String {
        var parts = ["CPU>\(Int(s.cpuAlert))%", "内存>\(Int(s.memAlert))%", "磁盘>\(Int(s.diskAlert))%"]
        if s.swapAlert > 0 { parts.append("Swap>\(Int(s.swapAlert))%") }
        if s.loadAlert > 0 { parts.append("负载>\(String(format: "%.1f", s.loadAlert))") }
        if s.latencyAlertMs > 0 { parts.append("延迟>\(s.latencyAlertMs)ms") }
        return parts.joined(separator: " ")
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: ServerStore
    @State private var newSiteName = ""
    @State private var importText = ""
    @State private var importResult = ""
    @State private var copiedBackup = false
    @State private var notifStatus = "检查中…"
    @State private var confirmingClearHistory = false
    @State private var allCSVURL: URL?
    @AppStorage("pulseTheme") private var themeRaw = PulseTheme.emerald.rawValue
    @AppStorage("pulseAppearance") private var appearanceRaw = PulseAppearance.system.rawValue

    var body: some View {
        Form {
            Section("站点") {
                ForEach(store.sites) { site in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(site.name)
                        }
                        Spacer()
                        Text("\(store.servers.filter { $0.siteID == site.id }.count) 台")
                            .font(.caption).foregroundStyle(.secondary)
                        if store.currentSiteID == site.id {
                            Image(systemName: "checkmark").foregroundStyle(.green)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.currentSiteID = site.id; store.publishSnapshot() }
                    .swipeActions {
                        if store.sites.count > 1 {
                            Button("删除", role: .destructive) { store.deleteSite(site) }
                        }
                    }
                }
                TextField("新站点名称", text: $newSiteName)
                Button("添加站点") {
                    store.addSite(name: newSiteName, baseURL: "", token: "")
                    newSiteName = ""
                }
            }
            Section("主题") {
                Picker("强调色", selection: $themeRaw) {
                    ForEach(PulseTheme.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                Picker("外观", selection: $appearanceRaw) {
                    ForEach(PulseAppearance.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                Text("本地主题即时生效。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("刷新与后台") {
                Stepper("实时刷新：每 \(Int(store.intervalSec)) 秒", value: $store.intervalSec, in: 1...300, step: 1)
                    .onChange(of: store.intervalSec) { _ in store.restartTimer() }
                Toggle("后台巡检告警", isOn: $store.backgroundAlerts)
                Stepper("告警防抖：连续 \(store.alertConfirmCount) 次才通知",
                        value: $store.alertConfirmCount, in: 1...10)
                Text("离线和阈值告警都要连续命中这么多次才发通知，恢复通知同理。1 次 = 立即通知；默认 3 次，前台约 \(Int(store.intervalSec) * store.alertConfirmCount) 秒确认。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("后台由系统择机唤醒（约 15 分钟起），刷当前站点，离线/超阈值/到期会发通知。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("备份与恢复") {
                ShareLink(item: store.exportBackup()) {
                    Label("导出配置（分享 JSON）", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = store.exportBackup()
                    copiedBackup = true
                } label: {
                    Label(copiedBackup ? "已复制到剪贴板" : "复制配置 JSON", systemImage: "doc.on.doc")
                }
                Text("备份含站点与服务器的 Token，别发给别人。导入为合并：重复的服务器会跳过，不会覆盖现有配置。")
                    .font(.footnote).foregroundStyle(.secondary)
                TextEditor(text: $importText)
                    .frame(minHeight: 90)
                    .overlay(alignment: .topLeading) {
                        if importText.isEmpty {
                            Text("把备份 JSON 粘贴到这里")
                                .foregroundStyle(.secondary).padding(.top, 8).padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                    }
                Button("合并导入") {
                    importResult = store.importBackup(importText)
                    if importResult.hasPrefix("导入完成") { importText = "" }
                }
                .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !importResult.isEmpty {
                    Text(importResult).font(.footnote)
                }
            }
            Section("数据与通知") {
                HStack {
                    Text("历史曲线")
                    Spacer()
                    Text("\(store.historyPointCount) 个点 · 保留 30 天")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let allCSVURL {
                    ShareLink(item: allCSVURL) {
                        Label("导出全部历史 CSV", systemImage: "square.and.arrow.up")
                    }
                }
                Button("清空历史曲线", role: .destructive) { confirmingClearHistory = true }
                    .disabled(store.historyPointCount == 0)
                HStack {
                    Text("通知权限")
                    Spacer()
                    Text(notifStatus).font(.caption).foregroundStyle(.secondary)
                }
                if notifStatus == "已关闭" {
                    Button("去系统设置开启通知") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }
            Section("小组件") {
                Text("长按桌面添加 Pulse 小组件。不选服务器时显示当前站点总览；选了就只显示选中的（已选 \(store.widgetServerIDs.count)/8 台，可跨站点）。自签时 App 与小组件都要带 App Group（group.com.example.pulse）。")
                    .font(.footnote)
                if store.servers.isEmpty {
                    Text("还没有服务器").foregroundStyle(.secondary)
                }
                ForEach(store.servers) { server in
                    HStack {
                        Image(systemName: store.widgetServerIDs.contains(server.id)
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(store.widgetServerIDs.contains(server.id) ? .green : .secondary)
                        VStack(alignment: .leading) {
                            Text(server.name)
                            Text(store.sites.first { $0.id == server.siteID }?.name ?? "")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let index = store.widgetServerIDs.firstIndex(of: server.id) {
                            Text("#\(index + 1)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.toggleWidgetServer(server) }
                }
                if !store.widgetServerIDs.isEmpty {
                    Button("清除选择（回到总览）") {
                        store.widgetServerIDs = []
                        store.publishSnapshot()
                    }
                }
            }
            Section("说明") {
                Text("只用自己的连接：服务器跑 agent/pulse-agent.py，类型选「自建 Agent」，URL 填 http://服务器:9100/metrics；HTTP/TCP 探活只看在线与延迟。")
                    .font(.footnote)
            }
        }
        .pulsePage()
        .navigationTitle("设置")
        .onAppear { allCSVURL = store.exportHistoryCSVFile() }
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

/// 终端 Tab：选服务器进 SSH。
struct TerminalTabView: View {
    @EnvironmentObject var store: ServerStore
    var body: some View {
        List {
            if store.servers.isEmpty {
                Text("还没有服务器，先去「指标」页添加").foregroundStyle(.secondary)
            }
            ForEach(store.servers) { server in
                NavigationLink { SSHView(server: server) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "terminal.fill").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name).bold()
                            Text(server.sshCommand).font(.caption.monospaced())
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        StatusPill(online: store.metrics[server.id]?.online == true)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .pulsePage()
        .navigationTitle("终端")
    }
}

/// 更多 Tab：流量 / 告警 / 运维 / 设置目录。
struct MoreView: View {
    var body: some View {
        List {
            Section {
                NavigationLink { TrafficView() } label: {
                    Label("流量", systemImage: "chart.bar")
                }
                NavigationLink { AlertsView() } label: {
                    Label("告警", systemImage: "bell.badge")
                }
                NavigationLink { OpsView() } label: {
                    Label("运维", systemImage: "wrench.and.screwdriver")
                }
            }
            Section {
                NavigationLink { SettingsView() } label: {
                    Label("设置", systemImage: "gearshape")
                }
            }
        }
        .pulsePage()
        .navigationTitle("更多")
    }
}
