import SwiftUI
import Charts

struct Glass: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.25)))
    }
}
extension View { func glass() -> some View { modifier(Glass()) } }

func pct(_ v: Double?) -> String { v.map { "\(Int($0))%" } ?? "—" }
func rate(_ v: Double?) -> String {
    guard let v else { return "—" }
    if v > 1048576 { return String(format: "%.1f MB/s", v / 1048576) }
    if v > 1024 { return String(format: "%.0f KB/s", v / 1024) }
    return "\(Int(v)) B/s"
}
func bytes(_ v: Double?) -> String {
    guard let v else { return "—" }
    if v > 1099511627776 { return String(format: "%.2f TB", v / 1099511627776) }
    if v > 1073741824 { return String(format: "%.1f GB", v / 1073741824) }
    if v > 1048576 { return String(format: "%.0f MB", v / 1048576) }
    if v > 1024 { return String(format: "%.0f KB", v / 1024) }
    return "\(Int(v)) B"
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

    var list: [ServerNode] {
        store.siteServers.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.host.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        TabView {
            NavigationStack { serverList }
                .tabItem { Label("服务器", systemImage: "server.rack") }
            NavigationStack { TrafficView() }
                .tabItem { Label("流量", systemImage: "chart.bar") }
            NavigationStack { AlertsView() }
                .tabItem { Label("告警", systemImage: "bell.badge") }
            NavigationStack { SettingsView() }
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .sheet(isPresented: $adding) {
            EditView(server: newServer()) { store.servers.append($0); store.scheduleExpiryReminders() }
        }
        .sheet(item: $editing) { s in
            EditView(server: s) { v in
                if let i = store.servers.firstIndex(where: { $0.id == v.id }) { store.servers[i] = v }
                store.scheduleExpiryReminders()
            }
        }
        .task { await store.refresh() }
    }

    func newServer() -> ServerNode {
        var s = ServerNode(name: "新服务器")
        s.siteID = store.currentSite?.id
        if let site = store.currentSite, !site.baseURL.isEmpty {
            s.url = site.baseURL
            s.token = site.token
        }
        return s
    }

    var serverList: some View {
        ScrollView {
            VStack(spacing: 14) {
                sitePicker
                summary
                if list.isEmpty { empty }
                ForEach(list) { s in
                    NavigationLink { DetailView(server: s) } label: {
                        ServerCard(server: s, metrics: store.metrics[s.id])
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("编辑") { editing = s }
                        Button("删除", role: .destructive) { store.servers.removeAll { $0.id == s.id } }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Pulse")
        .searchable(text: $query, prompt: "搜索服务器")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus.circle.fill").font(.title3) }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .refreshable { await store.refresh() }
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
        .padding(.horizontal).padding(.vertical, 8).glass()
    }

    var summary: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(store.onlineCount)/\(store.siteServers.count) 在线").font(.title2.bold())
                Text(store.refreshing ? "刷新中…" : "下拉刷新 · 每 \(Int(store.intervalSec)) 秒自动")
                    .foregroundStyle(.secondary).font(.caption)
            }
            Spacer()
            Image(systemName: "waveform.path.ecg").font(.largeTitle).foregroundStyle(.green)
        }
        .padding().glass()
    }

    var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "server.rack").font(.largeTitle)
            Text("本站还没有服务器").bold()
            Text("点右上角 + 添加。支持自建 Agent、哪吒、Komari、Beszel、HTTP/TCP 探活。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("添加服务器") { adding = true }.buttonStyle(.borderedProminent)
        }
        .padding().glass()
    }
}

struct ServerCard: View {
    let server: ServerNode
    let metrics: Metrics?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(metrics?.online == true ? Color.green : Color.red).frame(width: 10, height: 10)
                Text(server.name).bold()
                Spacer()
                if let text = expiryText(server), let days = server.daysToExpiry, days <= server.expiryRemindDays {
                    Label(text, systemImage: "calendar.badge.exclamationmark")
                        .font(.caption2).foregroundStyle(days < 0 ? .red : .orange)
                }
                Text(server.kind.rawValue).font(.caption).foregroundStyle(.secondary)
            }
            Text(server.host.isEmpty ? server.url : server.host)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 12) {
                mini("CPU", metrics?.cpu)
                mini("内存", metrics?.memory)
                mini("磁盘", metrics?.disk)
            }
            HStack {
                Label(rate(metrics?.netIn), systemImage: "arrow.down")
                Label(rate(metrics?.netOut), systemImage: "arrow.up")
                Spacer()
                if let l = metrics?.latencyMs { Text("\(Int(l)) ms").font(.caption) }
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack {
                Label(bytes(metrics?.trafficIn), systemImage: "arrow.down.circle")
                Label(bytes(metrics?.trafficOut), systemImage: "arrow.up.circle")
                Spacer()
                Text("负载 \(metrics?.load1.map { String(format: "%.2f", $0) } ?? "—")").font(.caption)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding().glass()
    }

    func mini(_ t: String, _ v: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(t).font(.caption); Spacer(); Text(pct(v)).font(.caption.bold()) }
            ProgressView(value: min(max((v ?? 0) / 100, 0), 1))
                .tint((v ?? 0) > 90 ? .red : (v ?? 0) > 70 ? .orange : .green)
        }
        .frame(maxWidth: .infinity)
    }
}

struct DetailView: View {
    @EnvironmentObject var store: ServerStore
    let server: ServerNode
    var m: Metrics? { store.metrics[server.id] }
    var live: ServerNode { store.servers.first { $0.id == server.id } ?? server }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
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
                chart("CPU / 内存 %", store.history[server.id] ?? [])
                infoCard
            }
            .padding()
        }
        .navigationTitle(server.name)
        .refreshable { await store.refresh() }
    }

    var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("状态", m?.online == true ? "在线" : "离线")
            row("负载", [m?.load1, m?.load5, m?.load15].map { $0.map { String(format: "%.2f", $0) } ?? "—" }.joined(separator: " / "))
            row("系统", m?.os.isEmpty == false ? m!.os : "—")
            row("运行时间", m?.uptime.map { "\(Int($0 / 86400)) 天 \(Int($0.truncatingRemainder(dividingBy: 86400) / 3600)) 小时" } ?? "—")
            row("流量", bytes(m?.trafficIn) + " ↓ / " + bytes(m?.trafficOut) + " ↑")
            if live.trafficQuotaGB > 0 {
                row("流量配额", "\(bytes(m?.trafficTotal)) / \(Int(live.trafficQuotaGB)) GB · 每月 \(live.trafficResetDay) 日重置")
            }
            row("到期", expiryText(live) ?? "未设置")
            row("Swap", pct(m?.swap))
            row("进程/连接", m?.processCount.map { "\(Int($0))" } ?? "—")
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
                    }
                }
                .chartYScale(domain: 0...100).frame(height: 180)
            }
        }
        .padding().glass()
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
                    TextField("URL（面板填域名即可，自动补接口）", text: $server.url).autocapitalization(.none)
                    SecureField("Token / API Key（可选）", text: $server.token)
                    Stepper("TCP 端口 \(server.port)", value: $server.port, in: 1...65535)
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
                }
                Section("告警") {
                    Toggle("开启告警", isOn: $server.alertsEnabled)
                    Stepper("CPU > \(Int(server.cpuAlert))%", value: $server.cpuAlert, in: 50...100, step: 5)
                    Stepper("内存 > \(Int(server.memAlert))%", value: $server.memAlert, in: 50...100, step: 5)
                    Stepper("磁盘 > \(Int(server.diskAlert))%", value: $server.diskAlert, in: 50...100, step: 5)
                }
            }
            .navigationTitle("编辑服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        server.expiryDate = hasExpiry ? expiry : nil
                        save(server)
                        dismiss()
                    }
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

    var body: some View {
        List {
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
            Section("阈值告警") {
                ForEach(store.servers) { s in
                    HStack {
                        Image(systemName: store.metrics[s.id]?.online == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(store.metrics[s.id]?.online == true ? .green : .red)
                        VStack(alignment: .leading) {
                            Text(s.name)
                            Text("CPU>\(Int(s.cpuAlert))% 内存>\(Int(s.memAlert))% 磁盘>\(Int(s.diskAlert))%")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(s.alertsEnabled ? "开" : "关").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("告警")
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: ServerStore
    @State private var newSiteName = ""
    @State private var newSiteURL = ""
    @State private var newSiteToken = ""

    var body: some View {
        Form {
            Section("站点") {
                ForEach(store.sites) { site in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(site.name)
                            if !site.baseURL.isEmpty {
                                Text(site.baseURL).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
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
                TextField("面板地址（可选）", text: $newSiteURL).autocapitalization(.none)
                SecureField("Token（可选）", text: $newSiteToken)
                Button("添加站点") {
                    store.addSite(name: newSiteName, baseURL: newSiteURL, token: newSiteToken)
                    newSiteName = ""; newSiteURL = ""; newSiteToken = ""
                }
            }
            Section("刷新与后台") {
                Stepper("每 \(Int(store.intervalSec)) 秒", value: $store.intervalSec, in: 10...300, step: 10)
                    .onChange(of: store.intervalSec) { _ in store.restartTimer() }
                Toggle("后台巡检告警", isOn: $store.backgroundAlerts)
                Text("后台由系统择机唤醒（约 15 分钟起），刷当前站点，离线/超阈值/到期会发通知。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("小组件") {
                Text("长按桌面添加 Pulse 小组件，看在线数、各机 CPU 和到期天数。自签时 App 与小组件都要带 App Group（group.com.example.pulse）。")
                    .font(.footnote)
            }
            Section("开源致谢") {
                Text("卡片布局与指标参考 Komari（komari-monitor/komari，MIT License，Copyright (c) 2025 Komari Moniter）。Pulse 为独立 iOS 客户端，可直连 Komari 面板 API。")
                    .font(.footnote)
            }
            Section("说明") {
                Text("自建 Agent：服务器跑 agent/pulse-agent.py，App 类型选「自建 Agent JSON」，URL 填 http://服务器:9100/metrics。哪吒/Komari/Beszel 填面板域名和 Token 即可。详见仓库 docs/。")
                    .font(.footnote)
            }
        }
        .navigationTitle("设置")
    }
}
