import SwiftUI
import Charts
import Network
import UIKit

// MARK: - 运维功能：延迟任务 / 远程文件 / Docker / 定时命令 / 通知渠道 / 状态页

struct PingPoint: Codable, Identifiable {
    var id = UUID(); var date = Date(); var ms: Double? // nil = 丢包
}
enum PingKind: String, Codable, CaseIterable, Identifiable {
    case tcp = "TCP", http = "HTTP", dns = "DNS"
    var id: String { rawValue }
}
struct PingTask: Codable, Identifiable {
    var id = UUID(); var name = ""; var kind: PingKind = .tcp
    var target = ""; var port = 443; var intervalSec = 60; var enabled = true
    var history: [PingPoint] = []
    var lossPercent: Double {
        guard !history.isEmpty else { return 0 }
        return Double(history.filter { $0.ms == nil }.count) / Double(history.count) * 100
    }
    var avgMs: Double? {
        let v = history.compactMap(\.ms); return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
}
struct ScheduledCommand: Codable, Identifiable {
    var id = UUID(); var name = ""; var serverID: UUID?; var command = ""
    var intervalHours = 24.0; var enabled = true; var lastRun: Date?; var lastOutput = ""
    var due: Bool { enabled && (lastRun == nil || Date().timeIntervalSince(lastRun!) >= intervalHours * 3600) }
}

@MainActor final class OpsStore: ObservableObject {
    @Published var pingTasks: [PingTask] = [] { didSet { save("pingTasks", pingTasks) } }
    @Published var commands: [ScheduledCommand] = [] { didSet { save("schedCmds", commands) } }
    @Published var running = false
    private var timer: Timer?
    private var ticking = false
    init() {
        if let d = UserDefaults.standard.data(forKey: "pingTasks"),
           let v = try? JSONDecoder().decode([PingTask].self, from: d) { pingTasks = v }
        if let d = UserDefaults.standard.data(forKey: "schedCmds"),
           let v = try? JSONDecoder().decode([ScheduledCommand].self, from: d) { commands = v }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }
    private func save<T: Encodable>(_ key: String, _ v: T) {
        if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
    }
    func tick() async {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        for task in pingTasks where task.enabled {
            let last = task.history.last?.date
            if last == nil || Date().timeIntervalSince(last!) >= Double(task.intervalSec) {
                await runPing(task.id)
            }
        }
    }
    func runPing(_ id: UUID) async {
        guard let i = pingTasks.firstIndex(where: { $0.id == id }) else { return }
        let task = pingTasks[i]
        let ms = await PingRunner.measure(task)
        guard let j = pingTasks.firstIndex(where: { $0.id == id }) else { return }
        pingTasks[j].history.append(PingPoint(ms: ms))
        if pingTasks[j].history.count > 500 { pingTasks[j].history.removeFirst(pingTasks[j].history.count - 500) }
    }
    func runAllPings() async {
        running = true; defer { running = false }
        for t in pingTasks where t.enabled { await runPing(t.id) }
    }
    /// 到期命令自动执行（打开运维页时调用）。失败不记 lastRun，下次还会重试，
    /// 不能一次网络抖动就等满一个周期。
    func runDueCommands(servers: [ServerNode]) async {
        for cmd in commands where cmd.due {
            await runCommand(cmd.id, servers: servers)
        }
    }
    func runCommand(_ id: UUID, servers: [ServerNode]) async {
        guard let i = commands.firstIndex(where: { $0.id == id }),
              let server = servers.first(where: { $0.id == commands[i].serverID }) else { return }
        do {
            let out = try await RemoteExec.run(server: server, command: commands[i].command)
            guard let j = commands.firstIndex(where: { $0.id == id }) else { return }
            commands[j].lastOutput = String(out.prefix(4000))
            commands[j].lastRun = Date()
        } catch {
            guard let j = commands.firstIndex(where: { $0.id == id }) else { return }
            commands[j].lastOutput = "失败：\(error.localizedDescription)"
        }
    }
}

enum PingRunner {
    static func measure(_ task: PingTask) async -> Double? {
        let start = Date()
        switch task.kind {
        case .http:
            var urlText = task.target
            if !urlText.contains("://") { urlText = "https://" + urlText }
            guard let url = URL(string: urlText) else { return nil }
            var req = URLRequest(url: url); req.timeoutInterval = 10; req.httpMethod = "GET"
            do { _ = try await URLSession.shared.data(for: req) } catch { return nil }
        case .tcp:
            let ok = await tcpConnect(host: task.target, port: task.port)
            if !ok { return nil }
        case .dns:
            let ok = await dnsQuery(server: task.target)
            if !ok { return nil }
        }
        return Date().timeIntervalSince(start) * 1000
    }
    static func tcpConnect(host: String, port: Int) async -> Bool {
        guard (1...65535).contains(port), !host.isEmpty else { return false }
        return await withCheckedContinuation { cont in
            let box = OnceBox()
            let conn = NWConnection(host: NWEndpoint.Host(host),
                                    port: NWEndpoint.Port(rawValue: UInt16(port)) ?? 443, using: .tcp)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    // 超时已先 resume 时不能再 resume，CheckedContinuation 二次 resume 会崩。
                    if box.tryResume() { conn.cancel(); cont.resume(returning: true) }
                case .failed, .cancelled, .waiting:
                    if box.tryResume() { conn.cancel(); cont.resume(returning: false) }
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                if box.tryResume() { conn.cancel(); cont.resume(returning: false) }
            }
        }
    }
    /// 向目标 DNS 服务器发一个真实 A 查询（example.com），收到响应算通。
    static func dnsQuery(server: String) async -> Bool {
        var packet: [UInt8] = [0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        for label in ["example", "com"] {
            packet.append(UInt8(label.count)); packet.append(contentsOf: Array(label.utf8))
        }
        packet.append(contentsOf: [0, 0, 1, 0, 1])
        return await withCheckedContinuation { cont in
            let box = OnceBox()
            let conn = NWConnection(host: NWEndpoint.Host(server), port: 53, using: .udp)
            conn.stateUpdateHandler = { state in
                if case .ready = state {
                    conn.send(content: Data(packet), completion: .contentProcessed { _ in })
                    conn.receiveMessage { data, _, _, _ in
                        // 校验是自己那条查询的响应：ID 一致且 QR 位为响应。
                        let ok = data.map { d in
                            d.count >= 12 && d[d.startIndex] == 0x12 && d[d.startIndex + 1] == 0x34
                                && (d[d.startIndex + 2] & 0x80) != 0
                        } ?? false
                        if box.tryResume() { conn.cancel(); cont.resume(returning: ok) }
                    }
                } else if case .failed = state {
                    if box.tryResume() { cont.resume(returning: false) }
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if box.tryResume() { conn.cancel(); cont.resume(returning: false) }
            }
        }
    }
}

// MARK: - 通知渠道（Webhook / Telegram / Bark，告警同步转发）

enum OpsNotifier {
    /// 通知渠道含 Bot Token / Bark Key，只存钥匙串；旧版本存 UserDefaults 的读到就迁移并删掉明文。
    static func secret(_ key: String) -> String {
        if let data = SSHKeychain.get(account: "notify:\(key)") {
            return String(decoding: data, as: UTF8.self)
        }
        if let legacy = UserDefaults.standard.string(forKey: key), !legacy.isEmpty {
            SSHKeychain.set(Data(legacy.utf8), account: "notify:\(key)")
            UserDefaults.standard.removeObject(forKey: key)
            return legacy
        }
        return ""
    }
    static func setSecret(_ key: String, _ value: String) {
        SSHKeychain.set(value.isEmpty ? nil : Data(value.utf8), account: "notify:\(key)")
        UserDefaults.standard.removeObject(forKey: key)
    }

    static func send(title: String, body: String) {
        let text = "\(title)\n\(body)"
        let hook = secret("notifyWebhook")
        if let url = URL(string: hook), !hook.isEmpty {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["title": title, "body": body, "text": text])
            URLSession.shared.dataTask(with: req).resume()
        }
        let token = secret("notifyTgToken"), chat = secret("notifyTgChat")
        if !token.isEmpty, !chat.isEmpty,
           let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["chat_id": chat, "text": text])
            URLSession.shared.dataTask(with: req).resume()
        }
        let bark = secret("notifyBark")
        if !bark.isEmpty {
            let t = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            let b = body.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? body
            if let url = URL(string: bark.hasSuffix("/") ? bark + "\(t)/\(b)" : bark + "/\(t)/\(b)") {
                URLSession.shared.dataTask(with: url).resume()
            }
        }
    }
}

// MARK: - SSH 远程执行（文件 / Docker / 命令共用）

@MainActor enum RemoteExec {
    static func run(server: ServerNode, command: String, stdin: Data? = nil) async throws -> String {
        let password = SSHKeychain.password(serverID: server.id) ?? ""
        let session = SSHSession()
        return try await session.exec(server: server, password: password, command: command, stdin: stdin)
    }
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

struct RemoteEntry: Identifiable {
    var id: String { name }
    var name: String; var isDir: Bool; var size: Int64; var modified: String
    static func parse(_ output: String) -> [RemoteEntry] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 3).map(String.init)
            guard parts.count == 4 else { return nil }
            return RemoteEntry(name: parts[3], isDir: parts[0] == "d",
                               size: Int64(parts[1]) ?? 0, modified: parts[2])
        }.sorted { ($0.isDir ? 0 : 1, $0.name.lowercased()) < ($1.isDir ? 0 : 1, $1.name.lowercased()) }
    }
}

// MARK: - 运维 Tab

struct OpsView: View {
    @EnvironmentObject var store: ServerStore
    @StateObject private var ops = OpsStore()
    var body: some View {
        ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                SectionHeader(title: "监控")
                VStack(spacing: 0) {
                    NavigationLink { PingTasksView(ops: ops) } label: {
                        MenuRow(title: "延迟任务",
                                subtitle: "TCP / HTTP / DNS 延迟与丢包",
                                systemImage: "waveform.path.ecg",
                                trailing: ops.pingTasks.isEmpty ? nil : "\(ops.pingTasks.count) 个")
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 48)
                    NavigationLink { UptimeView() } label: {
                        MenuRow(title: "90 天可用率",
                                subtitle: "按天估算在线率",
                                systemImage: "calendar.badge.checkmark")
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()

                SectionHeader(title: "远程运维（SSH）")
                VStack(spacing: 0) {
                    NavigationLink { RemoteFilesView() } label: {
                        MenuRow(title: "文件",
                                subtitle: "远程文件浏览与编辑",
                                systemImage: "folder")
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 48)
                    NavigationLink { DockerView() } label: {
                        MenuRow(title: "容器",
                                subtitle: "Docker 容器列表与资源占用",
                                systemImage: "shippingbox")
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 48)
                    NavigationLink { ScheduledCommandsView(ops: ops) } label: {
                        MenuRow(title: "定时命令",
                                subtitle: "远程命令手动 / 到期自动执行",
                                systemImage: "terminal",
                                trailing: ops.commands.isEmpty ? nil : "\(ops.commands.count) 个")
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()

                SectionHeader(title: "通知与分享")
                VStack(spacing: 0) {
                    NavigationLink { NotifyChannelsView() } label: {
                        MenuRow(title: "通知渠道",
                                subtitle: "Webhook / Telegram / Bark",
                                systemImage: "paperplane")
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 48)
                    NavigationLink { StatusPageView() } label: {
                        MenuRow(title: "状态页 / Agent",
                                subtitle: "导出状态页、复制 Agent 安装命令",
                                systemImage: "globe")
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
        .navigationTitle("运维")
        .task {
            await ops.tick()
            await ops.runDueCommands(servers: store.servers)
        }
    }
}

private struct PingTaskRow: View {
    let task: PingTask

    private var title: String {
        task.name.isEmpty ? task.target : task.name
    }

    private var lastText: String {
        guard let last = task.history.last else { return "未测" }
        guard let ms = last.ms else { return "丢包" }
        return String(format: "%.0f ms", ms)
    }

    private var lastColor: Color {
        guard let last = task.history.last else { return .secondary }
        return last.ms == nil ? .red : .green
    }

    private var detailText: String {
        var parts: [String] = []
        parts.append(task.kind.rawValue)
        if task.kind == .tcp {
            parts.append("\(task.target):\(task.port)")
        } else {
            parts.append(task.target)
        }
        parts.append("每 \(task.intervalSec)s")
        if let avg = task.avgMs {
            parts.append("平均 " + String(format: "%.0f ms", avg))
        } else {
            parts.append("平均 —")
        }
        parts.append("丢包 " + String(format: "%.1f%%", task.lossPercent))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).bold()
                Spacer()
                Text(lastText).foregroundStyle(lastColor)
            }
            Text(detailText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct PingTasksView: View {
    @ObservedObject var ops: OpsStore
    @State private var adding = false

    @ViewBuilder
    private var taskList: some View {
        ForEach(ops.pingTasks) { task in
            NavigationLink {
                PingDetailView(ops: ops, taskID: task.id)
            } label: {
                PingTaskRow(task: task)
            }
        }
        .onDelete { ops.pingTasks.remove(atOffsets: $0) }
    }

    @ViewBuilder
    private var emptyRow: some View {
        if ops.pingTasks.isEmpty {
            Text("还没有延迟任务。点右上 + 添加，比如 TCP 测节点 443、HTTP 测站点、DNS 测解析服务器。")
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        List {
            taskList
            emptyRow
        }
        .pulsePage()
        .navigationTitle("延迟任务")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                PulseIconButton(systemImage: "play.fill", label: "全部测一次") {
                    Task { await ops.runAllPings() }
                }
                PulseIconButton(systemImage: "plus", label: "添加延迟任务") { adding = true }
            }
        }
        .fullScreenCover(isPresented: $adding) { PingEditView { ops.pingTasks.append($0) } }
        .task { await ops.tick() }
    }
}

struct PingEditView: View {
    @Environment(\.dismiss) var dismiss
    @State private var task = PingTask()
    var onSave: (PingTask) -> Void
    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $task.name)
                Picker("类型", selection: $task.kind) {
                    ForEach(PingKind.allCases) { Text($0.rawValue).tag($0) }
                }
                TextField(task.kind == .http ? "URL 或域名" : "主机 / IP", text: $task.target)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if task.kind == .tcp {
                    Stepper("端口 \(task.port)", value: $task.port, in: 1...65535)
                }
                Stepper("间隔 \(task.intervalSec) 秒", value: $task.intervalSec, in: 10...3600, step: 10)
                Toggle("启用", isOn: $task.enabled)
            }
            .pulsePage()
            .navigationTitle("添加延迟任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minWidth: PulseLayout.iconButtonSize,
                               minHeight: PulseLayout.iconButtonSize)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("添加延迟任务") { onSave(task); dismiss() }
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .disabled(task.target.trimmingCharacters(in: .whitespaces).isEmpty)
                    .padding(.horizontal, PulseLayout.page)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
            }
        }
    }
}

struct PingDetailView: View {
    @ObservedObject var ops: OpsStore
    let taskID: UUID
    var task: PingTask? { ops.pingTasks.first { $0.id == taskID } }
    var body: some View {
        let chartPoints = Array((task?.history ?? []).suffix(120))
        let recent = Array((task?.history ?? []).suffix(30).reversed())
        return List {
            if let task {
                Section("概览") {
                    LabeledContent("目标", value: "\(task.kind.rawValue) \(task.target)")
                    LabeledContent("平均延迟", value: task.avgMs.map { String(format: "%.1f ms", $0) } ?? "—")
                    LabeledContent("丢包率", value: String(format: "%.1f%%", task.lossPercent))
                    LabeledContent("样本", value: "\(task.history.count)")
                    Button("立即测一次") { Task { await ops.runPing(taskID) } }
                        .frame(minHeight: PulseLayout.iconButtonSize)
                }
                Section("延迟曲线") {
                    Chart(chartPoints) { p in
                        if let ms = p.ms {
                            LineMark(x: .value("时间", p.date), y: .value("ms", ms))
                            PointMark(x: .value("时间", p.date), y: .value("ms", ms))
                        }
                    }.frame(height: 180)
                }
                Section("最近记录") {
                    ForEach(recent) { p in
                        HStack {
                            Text(p.date, style: .time).font(.caption)
                            Spacer()
                            Text(p.ms.map { String(format: "%.0f ms", $0) } ?? "丢包")
                                .foregroundStyle(p.ms == nil ? .red : .primary)
                        }
                    }
                }
            }
        }
        .pulsePage()
        .navigationTitle(task?.name ?? "延迟")
    }
}

struct UptimeView: View {
    @EnvironmentObject var store: ServerStore

    struct Row: Identifiable {
        let server: ServerNode
        let days: [Bool?]
        let rate: Double?
        var id: UUID { server.id }
    }

    var body: some View {
        // 每台 90 天格子整页只算一次，不在行渲染时反复扫历史。
        let rows: [Row] = store.servers.map { server in
            let points = store.history[server.id] ?? []
            return Row(server: server,
                       days: UptimeCalculator.dailyOnline(points: points),
                       rate: UptimeCalculator.rate(points: points))
        }
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                if rows.isEmpty {
                    EmptyStateCard(systemImage: "calendar.badge.checkmark",
                                   title: "还没有服务器",
                                   message: "先去「指标」页添加服务器。")
                } else {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(row.server.name).font(.headline).lineLimit(1)
                                Spacer()
                                Text(row.rate.map { String(format: "%.1f%%", $0 * 100) }
                                     ?? "暂无历史")
                                    .font(.subheadline.bold()).monospacedDigit()
                            }
                            HStack(spacing: 2) {
                                ForEach(0..<90, id: \.self) { index in
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(row.days[index] == true ? Color.green
                                              : row.days[index] == false ? Color.red
                                              : Color.gray.opacity(0.25))
                                        .frame(height: 22)
                                }
                            }
                        }
                        .padding(PulseLayout.cardPadding)
                        .plainCard()
                    }
                    Text("按天估算：历史只记录在线采样，首次采样之后没有记录的天算离线，之前灰色为无数据。历史最多保留 30 天，90 天里更早的天没有数据。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("90 天可用率")
    }
}

// MARK: - 远程文件

struct RemoteFilesView: View {
    @EnvironmentObject var store: ServerStore
    @State private var serverID: UUID?
    @State private var path = "/"
    @State private var entries: [RemoteEntry] = []
    @State private var status = "选服务器后点刷新"
    @State private var editingFile: String?
    @State private var fileText = ""
    @State private var busy = false
    @State private var deletingEntry: RemoteEntry?
    var server: ServerNode? { store.servers.first { $0.id == serverID } ?? store.servers.first }
    var body: some View {
        List {
            Section {
                Picker("服务器", selection: Binding(get: { server?.id }, set: { serverID = $0 })) {
                    ForEach(store.servers) { Text($0.name).tag(Optional($0.id)) }
                }
                TextField("路径", text: $path)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .frame(minHeight: PulseLayout.iconButtonSize)
                Text(store.servers.isEmpty ? "还没有服务器，先去「指标」页添加" : status)
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("上一级") {
                        path = (path as NSString).deletingLastPathComponent
                        if path.isEmpty { path = "/" }
                        Task { await load() }
                    }
                    .buttonStyle(PulseSecondaryButtonStyle())
                    Button("新建文件夹") { Task { await mkdir() } }
                        .buttonStyle(PulseSecondaryButtonStyle())
                    Button(busy ? "刷新中…" : "刷新") { Task { await load() } }
                        .buttonStyle(PulseSecondaryButtonStyle())
                }
                .disabled(busy || server == nil)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
            ForEach(entries) { e in
                Button {
                    if e.isDir {
                        path = path.hasSuffix("/") ? path + e.name : path + "/" + e.name
                        Task { await load() }
                    } else {
                        Task { await openFile(e) }
                    }
                } label: {
                    HStack {
                        Image(systemName: e.isDir ? "folder.fill" : "doc")
                            .foregroundStyle(e.isDir ? .blue : .secondary)
                        VStack(alignment: .leading) {
                            Text(e.name).foregroundStyle(.primary)
                            Text(e.isDir ? e.modified : "\(e.size) B · \(e.modified)")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if e.isDir { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                    }
                    .frame(minHeight: PulseLayout.menuRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions {
                    Button("删除", role: .destructive) { deletingEntry = e }
                }
            }
        }
        .pulsePage()
        .navigationTitle("文件")
        .confirmationDialog("删除 \(deletingEntry?.name ?? "")？", isPresented: Binding(
            get: { deletingEntry != nil }, set: { if !$0 { deletingEntry = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let deletingEntry { Task { await remove(deletingEntry) } }
                deletingEntry = nil
            }
            Button("取消", role: .cancel) { deletingEntry = nil }
        } message: {
            Text("在服务器上直接删除，不能恢复。")
        }
        .fullScreenCover(isPresented: Binding(get: { editingFile != nil }, set: { if !$0 { editingFile = nil } })) {
            NavigationStack {
                TextEditor(text: $fileText).font(.system(.caption, design: .monospaced))
                    .pulsePage()
                    .navigationTitle(editingFile ?? "文件")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { editingFile = nil }
                                .frame(minWidth: PulseLayout.iconButtonSize,
                                       minHeight: PulseLayout.iconButtonSize)
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        Button("保存到服务器") { Task { await saveFile() } }
                            .buttonStyle(PulsePrimaryButtonStyle())
                            .padding(.horizontal, PulseLayout.page)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial)
                    }
            }
        }
    }
    func load() async {
        guard let server else { return }
        busy = true; defer { busy = false }
        // 排除 . 和 ..（.. 能点进去还能删，后果是删上级目录）；stat 先 GNU 后 BSD，
        // 不能写成 stat|cut || fallback，管道退出码是 cut 的，fallback 永远不走。
        let cmd = "cd \(RemoteExec.shellQuote(path)) && for f in .* *; do [ -e \"$f\" ] || continue; [ \"$f\" = . ] && continue; [ \"$f\" = .. ] && continue; if [ -d \"$f\" ]; then t=d; else t=f; fi; sz=$(stat -c%s \"$f\" 2>/dev/null || stat -f%z \"$f\" 2>/dev/null); mt=$(stat -c%y \"$f\" 2>/dev/null); [ -n \"$mt\" ] || mt=$(stat -f%Sm \"$f\" 2>/dev/null); mt=$(printf %s \"$mt\" | cut -c1-16); printf '%s\\t%s\\t%s\\t%s\\n' \"$t\" \"$sz\" \"$mt\" \"$f\"; done"
        do {
            let out = try await RemoteExec.run(server: server, command: cmd)
            entries = RemoteEntry.parse(out)
            status = "\(entries.count) 项 · \(path)"
        } catch { status = "失败：\(error.localizedDescription)（先在详情 SSH 页存密码/密钥）" }
    }
    func openFile(_ entry: RemoteEntry) async {
        guard let server else { return }
        // 超过 256KB 只读前段再保存会把文件截断，直接拒绝编辑。
        guard entry.size <= 262144 else {
            status = "\(entry.name) 有 \(entry.size) 字节，超过 256KB 不在 App 里编辑，避免保存时截断"
            return
        }
        busy = true; defer { busy = false }
        let full = path.hasSuffix("/") ? path + entry.name : path + "/" + entry.name
        do {
            fileText = try await RemoteExec.run(server: server,
                command: "head -c 262144 \(RemoteExec.shellQuote(full))")
            editingFile = full
        } catch { status = "打开失败：\(error.localizedDescription)" }
    }
    func saveFile() async {
        guard let server, let full = editingFile else { return }
        do {
            // 内容走 SSH 通道 stdin 分片发送，不拼进命令（大文件 base64 拼命令会撑爆 SSH 包）。
            _ = try await RemoteExec.run(server: server,
                command: "cat > \(RemoteExec.shellQuote(full))",
                stdin: Data(fileText.utf8))
            status = "已保存 \(full)"; editingFile = nil
        } catch { status = "保存失败：\(error.localizedDescription)" }
    }
    func remove(_ e: RemoteEntry) async {
        guard let server else { return }
        let full = path.hasSuffix("/") ? path + e.name : path + "/" + e.name
        _ = try? await RemoteExec.run(server: server, command: "rm -rf \(RemoteExec.shellQuote(full))")
        await load()
    }
    func mkdir() async {
        guard let server else { return }
        let name = "pulse-\(Int(Date().timeIntervalSince1970))"
        _ = try? await RemoteExec.run(server: server,
            command: "mkdir -p \(RemoteExec.shellQuote(path + "/" + name))")
        await load()
    }
}

// MARK: - Docker

struct DockerView: View {
    @EnvironmentObject var store: ServerStore
    @State private var serverID: UUID?
    @State private var output = "选服务器后点「容器列表」或「资源占用」"
    @State private var busy = false
    var server: ServerNode? { store.servers.first { $0.id == serverID } ?? store.servers.first }
    var body: some View {
        List {
            Picker("服务器", selection: Binding(get: { server?.id }, set: { serverID = $0 })) {
                ForEach(store.servers) { Text($0.name).tag(Optional($0.id)) }
            }
            HStack(spacing: 12) {
                Button("容器列表") { Task { await run("docker ps -a --format 'table {{.Names}}\\t{{.Status}}\\t{{.Image}}\\t{{.Ports}}'") } }
                    .buttonStyle(PulseSecondaryButtonStyle())
                Button("资源占用") { Task { await run("docker stats --no-stream --format 'table {{.Name}}\\t{{.CPUPerc}}\\t{{.MemUsage}}\\t{{.NetIO}}'") } }
                    .buttonStyle(PulseSecondaryButtonStyle())
            }
            .disabled(busy || server == nil)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            Section("输出") {
                Text(output).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Section("快捷操作") {
                Text("重启/停止/日志：到「运维 → 定时命令」新建命令，如 docker restart 容器名、docker logs --tail 100 容器名。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .pulsePage()
        .navigationTitle("容器")
    }
    func run(_ cmd: String) async {
        guard let server else { return }
        busy = true; defer { busy = false }
        do { output = try await RemoteExec.run(server: server, command: cmd) }
        catch { output = "失败：\(error.localizedDescription)" }
    }
}

// MARK: - 定时命令

struct ScheduledCommandsView: View {
    @EnvironmentObject var store: ServerStore
    @ObservedObject var ops: OpsStore
    @State private var adding = false
    var body: some View {
        List {
            ForEach(ops.commands) { cmd in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(cmd.name.isEmpty ? cmd.command : cmd.name).bold().lineLimit(1)
                        Spacer()
                        Button("运行") { Task { await ops.runCommand(cmd.id, servers: store.servers) } }
                            .font(.subheadline.bold())
                            .frame(width: 72, height: PulseLayout.iconButtonSize)
                            .background(Color.accentColor.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
                            .contentShape(Rectangle())
                    }
                    Text("\(store.servers.first { $0.id == cmd.serverID }?.name ?? "未选服务器") · 每 \(cmd.intervalHours, specifier: "%.0f") 小时\(cmd.due ? " · 已到期" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                    if !cmd.lastOutput.isEmpty {
                        Text(cmd.lastOutput).font(.system(.caption2, design: .monospaced))
                            .lineLimit(6).textSelection(.enabled)
                    }
                }
            }
            .onDelete { ops.commands.remove(atOffsets: $0) }
            if ops.commands.isEmpty {
                Text("还没有命令。新建后可手动运行；到期命令在打开运维页时自动执行（如备份、重启服务、docker 操作）。")
                    .foregroundStyle(.secondary)
            }
        }
        .pulsePage()
        .navigationTitle("定时命令")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                PulseIconButton(systemImage: "plus", label: "添加定时命令") { adding = true }
            }
        }
        .fullScreenCover(isPresented: $adding) { CommandEditView { ops.commands.append($0) } }
        .task { await ops.runDueCommands(servers: store.servers) }
    }
}

struct CommandEditView: View {
    @EnvironmentObject var store: ServerStore
    @Environment(\.dismiss) var dismiss
    @State private var cmd = ScheduledCommand()
    var onSave: (ScheduledCommand) -> Void
    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $cmd.name)
                Picker("服务器", selection: $cmd.serverID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(store.servers) { Text($0.name).tag(Optional($0.id)) }
                }
                TextField("命令，如 docker restart web", text: $cmd.command, axis: .vertical)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Stepper("每 \(cmd.intervalHours, specifier: "%.0f") 小时", value: $cmd.intervalHours, in: 1...720)
                Toggle("启用自动执行", isOn: $cmd.enabled)
            }
            .pulsePage()
            .navigationTitle("添加定时命令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minWidth: PulseLayout.iconButtonSize,
                               minHeight: PulseLayout.iconButtonSize)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("添加定时命令") { onSave(cmd); dismiss() }
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .disabled(cmd.command.isEmpty || cmd.serverID == nil)
                    .padding(.horizontal, PulseLayout.page)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
            }
        }
    }
}

// MARK: - 通知渠道 / 状态页

struct NotifyChannelsView: View {
    // 含 Token/Key，只存钥匙串（OpsNotifier.secret/setSecret），不明文存 UserDefaults。
    @State private var webhook = ""
    @State private var tgToken = ""
    @State private var tgChat = ""
    @State private var bark = ""
    @State private var sent = false
    var body: some View {
        Form {
            Section("Webhook") {
                TextField("https://… 接收 JSON {title,body}", text: $webhook)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Section("Telegram") {
                TextField("Bot Token", text: $tgToken).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Chat ID", text: $tgChat).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Section("Bark") {
                TextField("https://api.day.app/你的Key", text: $bark)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Button(sent ? "已发送测试" : "发送测试通知") {
                OpsNotifier.send(title: "Pulse 测试", body: "通知渠道已接通")
                sent = true
            }
            .frame(minHeight: PulseLayout.iconButtonSize)
            Text("离线/恢复/阈值/到期告警会同步转发到已填渠道。Token/Key 只存本机钥匙串。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .pulsePage()
        .navigationTitle("通知渠道")
        .onAppear {
            webhook = OpsNotifier.secret("notifyWebhook")
            tgToken = OpsNotifier.secret("notifyTgToken")
            tgChat = OpsNotifier.secret("notifyTgChat")
            bark = OpsNotifier.secret("notifyBark")
        }
        .onChange(of: webhook) { OpsNotifier.setSecret("notifyWebhook", $0) }
        .onChange(of: tgToken) { OpsNotifier.setSecret("notifyTgToken", $0) }
        .onChange(of: tgChat) { OpsNotifier.setSecret("notifyTgChat", $0) }
        .onChange(of: bark) { OpsNotifier.setSecret("notifyBark", $0) }
    }
}

struct StatusPageView: View {
    @EnvironmentObject var store: ServerStore
    @State private var shareURL: URL?
    var body: some View {
        List {
            Section("公开状态页") {
                Text("生成一个静态 HTML 状态页（服务器在线/CPU/内存/到期），可分享或放到任意静态托管。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("生成状态页") { shareURL = makeStatusPage() }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                if let shareURL {
                    ShareLink(item: shareURL) {
                        Label("分享状态页", systemImage: "square.and.arrow.up")
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                }
            }
            Section("Agent 安装") {
                Text("在服务器上运行自带 agent（纯 Python 标准库）：")
                    .font(.caption).foregroundStyle(.secondary)
                Text("PULSE_TOKEN=你的令牌 python3 pulse-agent.py")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Button("复制安装命令") {
                    UIPasteboard.general.string =
                        "curl -fsSL https://raw.githubusercontent.com/gaoda212/pulse-server-probe-ios/main/agent/pulse-agent.py -o pulse-agent.py && PULSE_TOKEN=你的令牌 nohup python3 pulse-agent.py >/tmp/pulse.log 2>&1 &"
                }
                Text("然后在 Pulse 添加服务器，类型选「自建 Agent」，地址填 http://服务器IP:9100/metrics，Token 填同一令牌。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .pulsePage()
        .navigationTitle("状态页 / Agent")
    }
    func makeStatusPage() -> URL? {
        func esc(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let rows = store.servers.map { s -> String in
            let m = store.metrics[s.id]
            let online = m?.online == true
            return "<tr><td>\(esc(s.name))</td><td>\(online ? "🟢 在线" : "🔴 离线")</td><td>\(m?.cpu.map { String(format: "%.0f%%", $0) } ?? "—")</td><td>\(m?.memory.map { String(format: "%.0f%%", $0) } ?? "—")</td><td>\(esc(expiryText(s) ?? "—"))</td></tr>"
        }.joined()
        let html = """
        <!doctype html><html lang="zh"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Pulse 状态页</title><style>body{font-family:-apple-system,sans-serif;margin:24px}table{border-collapse:collapse;width:100%}td,th{padding:10px;border-bottom:1px solid #ddd;text-align:left}</style></head>
        <body><h1>服务器状态</h1><p>更新于 \(Date())</p><table><tr><th>服务器</th><th>状态</th><th>CPU</th><th>内存</th><th>到期</th></tr>\(rows)</table></body></html>
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-status.html")
        do {
            try html.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return nil }
    }
}

final class OnceBox {
    private var done = false; private let lock = NSLock()
    func tryResume() -> Bool { lock.lock(); defer { lock.unlock() }
        if done { return false }; done = true; return true }
}
