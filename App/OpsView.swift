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
        await withCheckedContinuation { cont in
            let box = OnceBox()
            let conn = NWConnection(host: NWEndpoint.Host(host),
                                    port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 443, using: .tcp)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: _ = box.tryResume(); conn.cancel(); cont.resume(returning: true)
                case .failed, .cancelled:
                    if box.tryResume() { cont.resume(returning: false) }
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
                        if box.tryResume() { conn.cancel(); cont.resume(returning: data != nil) }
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
    static func send(title: String, body: String) {
        let d = UserDefaults.standard
        let text = "\(title)\n\(body)"
        if let hook = d.string(forKey: "notifyWebhook"), let url = URL(string: hook), !hook.isEmpty {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["title": title, "body": body, "text": text])
            URLSession.shared.dataTask(with: req).resume()
        }
        if let token = d.string(forKey: "notifyTgToken"), let chat = d.string(forKey: "notifyTgChat"),
           !token.isEmpty, !chat.isEmpty,
           let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["chat_id": chat, "text": text])
            URLSession.shared.dataTask(with: req).resume()
        }
        if let bark = d.string(forKey: "notifyBark"), !bark.isEmpty {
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
    static func run(server: ServerNode, command: String) async throws -> String {
        let password = SSHKeychain.password(serverID: server.id) ?? ""
        let session = SSHSession()
        return try await session.exec(server: server, password: password, command: command)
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
        List {
            Section("监控") {
                NavigationLink { PingTasksView(ops: ops) } label: {
                    Label("延迟任务（TCP/HTTP/DNS）", systemImage: "waveform.path.ecg")
                }
                NavigationLink { UptimeView() } label: {
                    Label("90 天可用率", systemImage: "calendar.badge.checkmark")
                }
            }
            Section("远程运维（SSH）") {
                NavigationLink { RemoteFilesView() } label: {
                    Label("远程文件管理", systemImage: "folder")
                }
                NavigationLink { DockerView() } label: {
                    Label("Docker 容器", systemImage: "shippingbox")
                }
                NavigationLink { ScheduledCommandsView(ops: ops) } label: {
                    Label("定时 / 远程命令", systemImage: "terminal")
                }
            }
            Section("通知与分享") {
                NavigationLink { NotifyChannelsView() } label: {
                    Label("通知渠道（Webhook/Telegram/Bark）", systemImage: "paperplane")
                }
                NavigationLink { StatusPageView() } label: {
                    Label("状态页导出 / Agent 安装", systemImage: "globe")
                }
            }
        }
        .pulsePage()
        .navigationTitle("运维")
        .task { await ops.tick() }
    }
}

struct PingTasksView: View {
    @ObservedObject var ops: OpsStore
    @State private var adding = false
    var body: some View {
        List {
            ForEach(ops.pingTasks) { task in
                NavigationLink { PingDetailView(ops: ops, taskID: task.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(task.name.isEmpty ? task.target : task.name).bold()
                            Spacer()
                            Text(task.history.last?.ms.map { String(format: "%.0f ms", $0) } ?? "丢包")
                                .foregroundStyle(task.history.last?.ms == nil ? .red : .green)
                        }
                        Text("\(task.kind.rawValue) · \(task.target)\(task.kind == .tcp ? ":\(task.port)" : "") · 每 \(task.intervalSec)s · 平均 \(task.avgMs.map { String(format: "%.0f ms", $0) } ?? "—") · 丢包 \(String(format: "%.1f%%", task.lossPercent))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { ops.pingTasks.remove(atOffsets: $0) }
            if ops.pingTasks.isEmpty {
                Text("还没有延迟任务。点右上 + 添加，比如 TCP 测节点 443、HTTP 测站点、DNS 测解析服务器。")
                    .foregroundStyle(.secondary)
            }
        }
        .pulsePage()
        .navigationTitle("延迟任务")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await ops.runAllPings() } } label: { Image(systemName: "play.fill") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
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
            .navigationTitle("延迟任务")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(task); dismiss() }
                        .disabled(task.target.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}

struct PingDetailView: View {
    @ObservedObject var ops: OpsStore
    let taskID: UUID
    var task: PingTask? { ops.pingTasks.first { $0.id == taskID } }
    var body: some View {
        List {
            if let task {
                Section("概览") {
                    LabeledContent("目标", value: "\(task.kind.rawValue) \(task.target)")
                    LabeledContent("平均延迟", value: task.avgMs.map { String(format: "%.1f ms", $0) } ?? "—")
                    LabeledContent("丢包率", value: String(format: "%.1f%%", task.lossPercent))
                    LabeledContent("样本", value: "\(task.history.count)")
                    Button("立即测一次") { Task { await ops.runPing(taskID) } }
                }
                Section("延迟曲线") {
                    Chart(task.history.suffix(120)) { p in
                        if let ms = p.ms {
                            LineMark(x: .value("时间", p.date), y: .value("ms", ms))
                            PointMark(x: .value("时间", p.date), y: .value("ms", ms))
                        }
                    }.frame(height: 180)
                }
                Section("最近记录") {
                    ForEach(task.history.suffix(30).reversed()) { p in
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
    var body: some View {
        List(store.servers) { s in
            let days = uptimeDays(s)
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text(s.name).bold(); Spacer()
                    Text(days.isEmpty ? "暂无历史" : String(format: "%.1f%%", days.reduce(0, +) / Double(days.count) * 100))
                }
                HStack(spacing: 2) {
                    ForEach(0..<90, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(i < days.count ? (days[i] > 0.99 ? Color.green : days[i] > 0.9 ? .yellow : .red) : Color.gray.opacity(0.25))
                            .frame(height: 22)
                    }
                }
            }.padding(.vertical, 4)
        }
        .pulsePage()
        .navigationTitle("90 天可用率")
    }
    func uptimeDays(_ s: ServerNode) -> [Double] {
        let hist = store.history[s.id] ?? []
        guard !hist.isEmpty else { return [] }
        let cal = Calendar.current
        let grouped = Dictionary(grouping: hist) { cal.startOfDay(for: $0.date) }
        return grouped.keys.sorted().suffix(90).map { day in
            let pts = grouped[day] ?? []
            return pts.isEmpty ? 0 : 1.0 // 有采样点即当日在线采样，离线不写点
        }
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
    var server: ServerNode? { store.servers.first { $0.id == serverID } ?? store.servers.first }
    var body: some View {
        List {
            Section {
                Picker("服务器", selection: Binding(get: { server?.id }, set: { serverID = $0 })) {
                    ForEach(store.servers) { Text($0.name).tag(Optional($0.id)) }
                }
                HStack {
                    TextField("路径", text: $path).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("刷新") { Task { await load() } }.disabled(busy || server == nil)
                }
                Text(status).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("上一级") {
                        path = (path as NSString).deletingLastPathComponent
                        if path.isEmpty { path = "/" }
                        Task { await load() }
                    }
                    Spacer()
                    Button("新建文件夹") { Task { await mkdir() } }
                }
            }
            ForEach(entries) { e in
                Button {
                    if e.isDir {
                        path = path.hasSuffix("/") ? path + e.name : path + "/" + e.name
                        Task { await load() }
                    } else {
                        Task { await openFile(e.name) }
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
                }
                .swipeActions {
                    Button("删除", role: .destructive) { Task { await remove(e) } }
                }
            }
        }
        .pulsePage()
        .navigationTitle("文件")
        .fullScreenCover(isPresented: Binding(get: { editingFile != nil }, set: { if !$0 { editingFile = nil } })) {
            NavigationStack {
                TextEditor(text: $fileText).font(.system(.caption, design: .monospaced))
                    .pulsePage()
                    .navigationTitle(editingFile ?? "文件")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存到服务器") { Task { await saveFile() } }
                        }
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { editingFile = nil }
                        }
                    }
            }
        }
    }
    func load() async {
        guard let server else { return }
        busy = true; defer { busy = false }
        let cmd = "cd \(RemoteExec.shellQuote(path)) && for f in .* *; do [ -e \"$f\" ] || continue; [ \"$f\" = . ] && continue; if [ -d \"$f\" ]; then t=d; else t=f; fi; printf '%s\\t%s\\t%s\\t%s\\n' \"$t\" \"$(stat -c%s \"$f\" 2>/dev/null || stat -f%z \"$f\")\" \"$(stat -c%y \"$f\" 2>/dev/null | cut -c1-16 || stat -f%Sm \"$f\")\" \"$f\"; done"
        do {
            let out = try await RemoteExec.run(server: server, command: cmd)
            entries = RemoteEntry.parse(out)
            status = "\(entries.count) 项 · \(path)"
        } catch { status = "失败：\(error.localizedDescription)（先在详情 SSH 页存密码/密钥）" }
    }
    func openFile(_ name: String) async {
        guard let server else { return }
        busy = true; defer { busy = false }
        let full = path.hasSuffix("/") ? path + name : path + "/" + name
        do {
            fileText = try await RemoteExec.run(server: server,
                command: "head -c 262144 \(RemoteExec.shellQuote(full))")
            editingFile = full
        } catch { status = "打开失败：\(error.localizedDescription)" }
    }
    func saveFile() async {
        guard let server, let full = editingFile else { return }
        let b64 = Data(fileText.utf8).base64EncodedString()
        do {
            _ = try await RemoteExec.run(server: server,
                command: "printf %s \(RemoteExec.shellQuote(b64)) | base64 -d > \(RemoteExec.shellQuote(full)) && echo OK")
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
    @State private var output = "点刷新查看容器"
    @State private var busy = false
    var server: ServerNode? { store.servers.first { $0.id == serverID } ?? store.servers.first }
    var body: some View {
        List {
            Picker("服务器", selection: Binding(get: { server?.id }, set: { serverID = $0 })) {
                ForEach(store.servers) { Text($0.name).tag(Optional($0.id)) }
            }
            HStack {
                Button("容器列表") { Task { await run("docker ps -a --format 'table {{.Names}}\\t{{.Status}}\\t{{.Image}}\\t{{.Ports}}'") } }
                Spacer()
                Button("资源占用") { Task { await run("docker stats --no-stream --format 'table {{.Name}}\\t{{.CPUPerc}}\\t{{.MemUsage}}\\t{{.NetIO}}'") } }
            }.disabled(busy || server == nil)
            Section("输出") {
                Text(output).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Section("快捷操作（在定时命令里可写任意 docker 命令）") {
                Text("重启/停止/日志：到「定时 / 远程命令」新建命令，如 docker restart 容器名、docker logs --tail 100 容器名。")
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
                        Button("运行") { Task { await run(cmd.id) } }.buttonStyle(.bordered)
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
                Text("还没有命令。新建后可手动运行；到期命令在打开 App 时自动执行（如备份、重启服务、docker 操作）。")
                    .foregroundStyle(.secondary)
            }
        }
        .pulsePage()
        .navigationTitle("定时命令")
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .fullScreenCover(isPresented: $adding) { CommandEditView { ops.commands.append($0) } }
        .task {
            for cmd in ops.commands where cmd.due { await run(cmd.id) }
        }
    }
    func run(_ id: UUID) async {
        guard let i = ops.commands.firstIndex(where: { $0.id == id }),
              let server = store.servers.first(where: { $0.id == ops.commands[i].serverID }) else { return }
        do {
            let out = try await RemoteExec.run(server: server, command: ops.commands[i].command)
            ops.commands[i].lastOutput = String(out.prefix(4000))
        } catch {
            ops.commands[i].lastOutput = "失败：\(error.localizedDescription)"
        }
        ops.commands[i].lastRun = Date()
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
            .navigationTitle("远程命令")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(cmd); dismiss() }
                        .disabled(cmd.command.isEmpty || cmd.serverID == nil)
                }
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}

// MARK: - 通知渠道 / 状态页

struct NotifyChannelsView: View {
    @AppStorage("notifyWebhook") private var webhook = ""
    @AppStorage("notifyTgToken") private var tgToken = ""
    @AppStorage("notifyTgChat") private var tgChat = ""
    @AppStorage("notifyBark") private var bark = ""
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
            Text("离线/恢复/阈值/到期告警会同步转发到已填渠道。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .pulsePage()
        .navigationTitle("通知渠道")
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
                Button("生成并分享状态页") { shareURL = makeStatusPage() }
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
                Text("然后在 Pulse 添加服务器，类型选「自建 Agent JSON」，地址填 http://服务器IP:9100/metrics，Token 填同一令牌。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .pulsePage()
        .navigationTitle("状态页 / Agent")
        .fullScreenCover(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let shareURL { ShareSheet(items: [shareURL]) }
        }
    }
    func makeStatusPage() -> URL? {
        let rows = store.servers.map { s -> String in
            let m = store.metrics[s.id]
            let online = m?.online == true
            return "<tr><td>\(s.name)</td><td>\(online ? "🟢 在线" : "🔴 离线")</td><td>\(m?.cpu.map { String(format: "%.0f%%", $0) } ?? "—")</td><td>\(m?.memory.map { String(format: "%.0f%%", $0) } ?? "—")</td><td>\(expiryText(s) ?? "—")</td></tr>"
        }.joined()
        let html = """
        <!doctype html><html lang="zh"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Pulse 状态页</title><style>body{font-family:-apple-system,sans-serif;margin:24px}table{border-collapse:collapse;width:100%}td,th{padding:10px;border-bottom:1px solid #ddd;text-align:left}</style></head>
        <body><h1>服务器状态</h1><p>更新于 \(Date())</p><table><tr><th>服务器</th><th>状态</th><th>CPU</th><th>内存</th><th>到期</th></tr>\(rows)</table></body></html>
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-status.html")
        try? html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

final class OnceBox {
    private var done = false; private let lock = NSLock()
    func tryResume() -> Bool { lock.lock(); defer { lock.unlock() }
        if done { return false }; done = true; return true }
}
