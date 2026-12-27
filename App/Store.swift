import Foundation
import UserNotifications
import WidgetKit

@MainActor final class ServerStore: ObservableObject {
    /// 派生数据版本号：HomeModel 共享快照缓存的失效键。只在下面五项
    /// 真变化时递增（didSet 里比对 oldValue，等值赋值不算）。
    /// 故意不用 @Published：变化本身已由对应 @Published 触发重绘，
    /// 再发布一次只会让全 Tab 多重绘一轮；本值只在 make 时被读。
    /// init 里赋值不触发 didSet，版本保持 0——缓存此时为空，
    /// 首次 make 必算，不影响正确性。
    private(set) var dataVersion = 0
    @Published var sites: [Site] = [] {
        didSet {
            if oldValue != sites { dataVersion &+= 1 }
            saveSites()
        }
    }
    @Published var currentSiteID: UUID? {
        didSet {
            if oldValue != currentSiteID { dataVersion &+= 1 }
            UserDefaults.standard.set(currentSiteID?.uuidString, forKey: "currentSite")
        }
    }
    @Published var servers: [ServerNode] = [] {
        didSet {
            if oldValue != servers { dataVersion &+= 1 }
            save()
        }
    }
    @Published var metrics: [UUID: Metrics] = [:] {
        didSet { if oldValue != metrics { dataVersion &+= 1 } }
    }
    @Published var history: [UUID: [HistoryPoint]] = [:] {
        didSet {
            if Self.historyChanged(from: oldValue, to: history) { dataVersion &+= 1 }
        }
    }
    /// 不 @Published：每轮刷新改两次，发布就等于每轮多两次
    /// 全树失效；界面靠 metrics 本身更新，不靠这两个字段。
    private(set) var refreshing = false
    private(set) var lastRefreshAt: Date?
    @Published var intervalSec = 30.0 { didSet { UserDefaults.standard.set(intervalSec, forKey: "interval") } }
    @Published var backgroundAlerts = true {
        didSet { UserDefaults.standard.set(backgroundAlerts, forKey: "bgAlerts") }
    }
    /// 告警防抖：连续命中这么多次才通知，恢复同理。1 = 立即通知（旧行为）。
    @Published var alertConfirmCount = 3 {
        didSet { UserDefaults.standard.set(alertConfirmCount, forKey: "alertConfirmCount") }
    }
    /// 小组件显示的服务器（空 = 当前站点总览），同步到 App Group 给小组件读。
    @Published var widgetServerIDs: [UUID] = [] {
        didSet {
            PulseShared.saveWidgetSelection(widgetServerIDs.map(\.uuidString))
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    /// 上次保存时各站点/设备的 token（内存值）。保存时据此同步 Keychain：
    /// 非空写入；由非空变空（用户在编辑页清掉）才删 Keychain。
    /// 启动时若 Keychain 读不到（设备未解锁等）内存 token 为空、这里也为空，
    /// 保存不会误删 Keychain 里真正的 token。
    private var lastSavedSiteTokens: [UUID: String] = [:]
    private var lastSavedServerTokens: [UUID: String] = [:]
    private static let historyQueue = DispatchQueue(label: "pulse.history.save")
    private var timer: Timer?
    private var alerted: Set<String> = [] {
        didSet { UserDefaults.standard.set(Array(alerted), forKey: "alertedKeys") }
    }
    /// 每台服务器的告警防抖状态，持久化以便后台巡检跨启动接着计数。
    private var debouncers: [UUID: AlertDebouncer] = [:] {
        didSet {
            if let d = try? JSONEncoder().encode(debouncers) {
                UserDefaults.standard.set(d, forKey: "alertDebouncers")
            }
        }
    }

    init() {
        if let d = UserDefaults.standard.data(forKey: "sites"),
           let v = try? JSONDecoder().decode([Site].self, from: d), !v.isEmpty { sites = v }
        if sites.isEmpty { sites = [Site()] }
        if let s = UserDefaults.standard.string(forKey: "currentSite"), let u = UUID(uuidString: s),
           sites.contains(where: { $0.id == u }) { currentSiteID = u } else { currentSiteID = sites.first?.id }
        if let d = UserDefaults.standard.data(forKey: "servers"),
           let v = try? JSONDecoder().decode([ServerNode].self, from: d) { servers = v }
        // 重复 id（手改/旧备份污染）会让 Dictionary(uniqueKeysWithValues:)
        // 直接崩、SwiftUI 列表串行：启动时按 id 去重保留第一份。
        var seenSiteIDs = Set<UUID>()
        sites = sites.filter { seenSiteIDs.insert($0.id).inserted }
        if sites.isEmpty { sites = [Site()] }
        var seenServerIDs = Set<UUID>()
        servers = servers.filter { seenServerIDs.insert($0.id).inserted }
        // 旧数据迁移到默认站点
        let fallback = sites.first?.id
        for i in servers.indices where servers[i].siteID == nil { servers[i].siteID = fallback }
        // R2S 预填（用户要求不用填）：首次启动自动加 nanopi-r2s，
        // Agent 局域网/tailnet 来源免 token（见 agent is_private_client），
        // 不用填地址不用填 Key；只种一次，删掉后不再加回。
        // 连接信息写死：R2S 永远在，不用添加不用填。
        let hasR2S = servers.contains {
            $0.host.contains(HomeNetwork.r2sLANHost)
                || $0.url.contains(HomeNetwork.r2sLANHost)
                || $0.name.lowercased().contains("r2s")
        }
        if !hasR2S {
            var r2s = ServerNode(name: "nanopi-r2s")
            r2s.siteID = fallback
            r2s.host = HomeNetwork.r2sLANHost
            r2s.kind = .customJSON
            r2s.url = HomeNetwork.r2sMetricsURL
            r2s.group = "家庭网络"
            servers.insert(r2s, at: 0)
        }
        if let d = UserDefaults.standard.data(forKey: "history"),
           let v = try? JSONDecoder().decode([UUID: [HistoryPoint]].self, from: d) { history = v }
        intervalSec = UserDefaults.standard.double(forKey: "interval")
        // 默认 15 秒（与历史采样对齐）：5 秒一轮全树重绘是
        // 界面不流畅主因。NaN 比较全为 false，单独挡。
        if !intervalSec.isFinite || intervalSec < 3 { intervalSec = 15 }
        if intervalSec > 300 { intervalSec = 300 }
        if UserDefaults.standard.object(forKey: "bgAlerts") != nil {
            backgroundAlerts = UserDefaults.standard.bool(forKey: "bgAlerts")
        }
        if UserDefaults.standard.object(forKey: "alertConfirmCount") != nil {
            alertConfirmCount = min(max(UserDefaults.standard.integer(forKey: "alertConfirmCount"), 1), 10)
        }
        if let d = UserDefaults.standard.data(forKey: "alertDebouncers"),
           let v = try? JSONDecoder().decode([UUID: AlertDebouncer].self, from: d) { debouncers = v }
        widgetServerIDs = PulseShared.loadWidgetSelection().compactMap(UUID.init(uuidString:))
        if let keys = UserDefaults.standard.stringArray(forKey: "alertedKeys") {
            let today = String(Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970))
            alerted = Set(keys.filter { !$0.hasPrefix("expiry-") || $0.hasSuffix(today) })
        }
        let liveIDs = Set(servers.map(\.id))
        history = history.filter { liveIDs.contains($0.key) }
            .mapValues { HistoryPolicy.prune($0) }
        lastSavedSiteTokens = Dictionary(uniqueKeysWithValues: sites.map { ($0.id, $0.token) })
        lastSavedServerTokens = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0.token) })
        // 旧 JSON 明文 token 已在解码时迁移进 Keychain；逐个回读验证都对得上，
        // 才立刻重写 JSON 清掉明文。验证不过（如设备未解锁 Keychain 读不到）
        // 就保留旧 JSON，下次启动再迁，不冒险丢 token。
        let tokensMigrated = sites.allSatisfy {
            $0.token.isEmpty || KeychainHelper.load(key: $0.tokenKeychainKey) == $0.token
        } && servers.allSatisfy {
            $0.token.isEmpty || KeychainHelper.load(key: $0.tokenKeychainKey) == $0.token
        }
        if tokensMigrated { saveSites(); save() }
        // 没添加服务器前不弹通知授权框；有服务器（或用户打开后台巡检）时才请求。
        if !servers.isEmpty { requestNotificationAuthorization() }
        restartTimer()
        scheduleExpiryReminders()
    }

    /// 历史是否真变化只看指纹（键集 + 每台点数 + 首尾点 id/时间）：
    /// HistoryPoint 没 Equatable，全量比对在等值赋值时要扫完每台
    /// 至多 6000 个点，反而拖慢刷新。现有写入只有追加/修剪/清空/
    /// 删台，都会改指纹；原地改中间点的数值不改指纹，但没有这种
    /// 写入路径，且 HomeModel 缓存 60 秒过期兜底。
    private static func historyChanged(from old: [UUID: [HistoryPoint]],
                                       to new: [UUID: [HistoryPoint]]) -> Bool {
        guard old.count == new.count else { return true }
        for (id, oldPoints) in old {
            guard let newPoints = new[id],
                  newPoints.count == oldPoints.count,
                  newPoints.first?.id == oldPoints.first?.id,
                  newPoints.last?.id == oldPoints.last?.id,
                  newPoints.last?.date == oldPoints.last?.date else { return true }
        }
        return false
    }

    func requestNotificationAuthorization() {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// 回到前台时数据已过期就立刻刷，不等下一个定时周期。
    func refreshIfStale() async {
        guard let last = lastRefreshAt else { await refresh(); return }
        if Date().timeIntervalSince(last) >= max(intervalSec, 3) { await refresh() }
    }

    var currentSite: Site? { sites.first { $0.id == currentSiteID } ?? sites.first }
    var siteServers: [ServerNode] {
        guard let id = currentSite?.id else { return servers }
        return servers.filter { $0.siteID == id }
    }
    var onlineCount: Int { siteServers.filter { metrics[$0.id]?.online == true }.count }

    func save() {
        syncTokens(servers.map { ($0.id, $0.token, $0.tokenKeychainKey) },
                   lastSaved: &lastSavedServerTokens)
        if let d = try? JSONEncoder().encode(servers) { UserDefaults.standard.set(d, forKey: "servers") }
    }
    func saveSites() {
        syncTokens(sites.map { ($0.id, $0.token, $0.tokenKeychainKey) },
                   lastSaved: &lastSavedSiteTokens)
        if let d = try? JSONEncoder().encode(sites) { UserDefaults.standard.set(d, forKey: "sites") }
    }
    /// token 同步进 Keychain（编码本身不写明文，见 Models）。
    /// 复制/导入换了新 id 的设备靠这里把内存 token 写到新 key 下。
    private func syncTokens(_ items: [(id: UUID, token: String, key: String)],
                            lastSaved: inout [UUID: String]) {
        for item in items {
            if !item.token.isEmpty {
                if lastSaved[item.id] != item.token {
                    KeychainHelper.save(item.token, key: item.key)
                }
            } else if let previous = lastSaved[item.id], !previous.isEmpty {
                KeychainHelper.delete(key: item.key)
            }
        }
        lastSaved = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.token) })
    }
    func addSite(name: String, baseURL: String, token: String) {
        let site = Site(name: name.isEmpty ? "站点 \(sites.count + 1)" : name, baseURL: baseURL, token: token)
        sites.append(site)
        currentSiteID = site.id
    }
    func deleteSite(_ site: Site) {
        guard sites.count > 1 else { return }
        // 站点下的服务器一起删，历史/告警/小组件选择/到期通知也要清干净，
        // 否则删掉的服务器还会弹到期提醒。
        KeychainHelper.delete(key: site.tokenKeychainKey)
        for server in servers where server.siteID == site.id {
            KeychainHelper.delete(key: server.tokenKeychainKey)
            metrics[server.id] = nil
            history[server.id] = nil
            debouncers[server.id] = nil
            UNUserNotificationCenter.current()
                .removePendingNotificationRequests(withIdentifiers: ["expiry-sched-\(server.id.uuidString)"])
        }
        // 小组件选择一次批量清：逐台 removeAll 每台都触发落盘+刷时间线。
        let removedUUIDs = Set(servers.filter { $0.siteID == site.id }.map(\.id))
        if widgetServerIDs.contains(where: { removedUUIDs.contains($0) }) {
            widgetServerIDs.removeAll { removedUUIDs.contains($0) }
        }
        let removedIDs = Set(removedUUIDs.map(\.uuidString))
        alerted = alerted.filter { key in !removedIDs.contains { key.contains($0) } }
        servers.removeAll { $0.siteID == site.id }
        sites.removeAll { $0.id == site.id }
        if currentSiteID == site.id { currentSiteID = sites.first?.id }
        persistHistory()
        publishSnapshot()
    }

    func restartTimer() {
        timer?.invalidate()
        let interval = max(intervalSec, 3)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
        // 给系统合并唤醒的余地，省电且不影响秒级精度需求。
        timer?.tolerance = interval * 0.1
    }

    /// 前台定时与后台 BGAppRefresh 共用。后台时只刷当前站点，省电。
    /// 整轮结果先收齐再一次性发布：逐台赋值 metrics/history 会让整个
    /// 界面在一轮刷新里重绘 N 次，是滑动卡顿的主因之一。
    func refresh(background: Bool = false) async {
        if refreshing { return }
        refreshing = true
        defer { refreshing = false }
        let targets = background ? siteServers : servers
        var results: [UUID: Metrics] = [:]
        // 并发封顶 8：设备多时一轮全并发会把连接池和电量一起打满，
        // 滑动窗口逐个补位，总耗时基本不变。
        await withTaskGroup(of: (UUID, Metrics).self) { group in
            var iterator = targets.makeIterator()
            for _ in 0..<min(8, targets.count) {
                if let server = iterator.next() {
                    group.addTask { (server.id, await ProbeClient.fetch(server)) }
                }
            }
            for await (id, metrics) in group {
                results[id] = metrics
                if let server = iterator.next() {
                    group.addTask { (server.id, await ProbeClient.fetch(server)) }
                }
            }
        }
        // 后台巡检被系统过期取消时，被取消的请求会以「离线」回来：
        // 整轮作废，不发布假离线、不触发告警防抖计数。
        if Task.isCancelled { return }
        var newMetrics = metrics
        var newHistory = history
        var historyChanged = false
        for server in targets {
            guard let result = results[server.id] else { continue }
            // 刷新期间被编辑/删除的服务器丢弃本轮结果，避免旧配置的指标
            // 盖掉新配置、或给已删服务器发告警。
            guard servers.first(where: { $0.id == server.id }) == server else { continue }
            newMetrics[server.id] = result
            // 离线不写零点，避免曲线被拉到 0 误导。
            // 历史最多 15 秒写一个点：高频刷新时不然点数暴涨，
            // 还要频繁把整份历史 JSON 编码落盘，滑动和耗电都受影响。
            if result.online {
                var points = newHistory[server.id] ?? []
                if points.last.map({ Date().timeIntervalSince($0.date) >= 15 }) ?? true {
                    points.append(HistoryPoint(
                        cpu: result.cpu ?? 0, memory: result.memory ?? 0,
                        netIn: result.netIn ?? 0, netOut: result.netOut ?? 0,
                        trafficIn: result.trafficIn ?? 0, trafficOut: result.trafficOut ?? 0,
                        disk: result.disk ?? 0, latencyMs: result.latencyMs ?? 0,
                        load1: result.load1 ?? 0, swap: result.swap ?? 0))
                    newHistory[server.id] = HistoryPolicy.prune(points)
                    historyChanged = true
                }
            }
            let usageGB: Double? = server.trafficQuotaGB > 0
                ? TrafficQuota.cycleUsage(
                    currentTotal: result.trafficTotal,
                    history: newHistory[server.id] ?? [],
                    resetDay: server.trafficResetDay).map { $0 / 1073741824 }
                : nil
            checkAlert(server, result, trafficUsageGB: usageGB)
        }
        let liveIDs = Set(servers.map(\.id))
        var filteredMetrics = newMetrics.filter { liveIDs.contains($0.key) }
        // 值没变不发布（updatedAt 每轮都变，比对时先对齐旧值）：
        // 每轮无条件赋值会让五 Tab 全部重绘，滑动必卡。
        for (id, value) in filteredMetrics {
            if let old = metrics[id] {
                // 易变字段不参与去重比对：延迟/运行时长每轮必变，
                // 不排除则去重永远不命中、每轮全树重绘。
                var probe = value
                probe.updatedAt = old.updatedAt
                probe.latencyMs = old.latencyMs
                probe.uptime = old.uptime
                if var ts = probe.tailscale, let oldTs = old.tailscale {
                    ts.peers = oldTs.peers
                    probe.tailscale = ts
                }
                if probe == old { filteredMetrics[id] = old }
            }
        }
        if filteredMetrics != metrics { metrics = filteredMetrics }
        if historyChanged {
            history = newHistory.filter { liveIDs.contains($0.key) }
        }
        if historyChanged { persistHistory() }
        lastRefreshAt = Date()
        checkExpiry()
        publishSnapshot()
    }

    private var lastPublished: PulseSnapshot?
    func publishSnapshot() {
        func widget(_ s: ServerNode) -> WidgetServer {
            WidgetServer(id: s.id.uuidString, name: s.name,
                         online: metrics[s.id]?.online == true,
                         cpu: metrics[s.id]?.cpu, memory: metrics[s.id]?.memory,
                         disk: metrics[s.id]?.disk, daysToExpiry: s.daysToExpiry)
        }
        let snapshot = PulseSnapshot(updatedAt: Date(), siteName: currentSite?.name ?? "",
                      onlineCount: onlineCount, totalCount: siteServers.count,
                      servers: siteServers.map(widget), allServers: servers.map(widget))
        // 内容没变（只差时间）就不重写快照、不刷小组件时间线：
        // 每轮刷新都 reload 会很快耗尽小组件刷新预算，之后反而刷不动。
        if let last = lastPublished,
           last.siteName == snapshot.siteName,
           last.onlineCount == snapshot.onlineCount,
           last.totalCount == snapshot.totalCount,
           last.servers == snapshot.servers,
           last.allServers == snapshot.allServers,
           Date().timeIntervalSince(last.updatedAt) < 900 {
            return
        }
        lastPublished = snapshot
        snapshot.save()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func toggleWidgetServer(_ server: ServerNode) {
        if let i = widgetServerIDs.firstIndex(of: server.id) {
            widgetServerIDs.remove(at: i)
        } else if widgetServerIDs.count < 8 {
            widgetServerIDs.append(server.id)
        }
        publishSnapshot()
    }

    func notify(id: String, title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
        OpsNotifier.send(title: title, body: body)
    }

    func checkAlert(_ s: ServerNode, _ m: Metrics, trafficUsageGB: Double? = nil) {
        guard s.alertsEnabled else {
            if debouncers[s.id] != nil { debouncers[s.id] = nil }
            return
        }
        var debouncer = debouncers[s.id] ?? AlertDebouncer()
        let events = debouncer.process(issues: AlertEngine.issues(server: s, metrics: m, trafficUsageGB: trafficUsageGB),
                                       confirmCount: alertConfirmCount)
        if debouncers[s.id] != debouncer { debouncers[s.id] = debouncer }
        if !events.triggered.isEmpty {
            notify(id: "alert-\(s.id.uuidString)-\(Int(Date().timeIntervalSince1970))",
                   title: s.name,
                   body: events.triggered.map(\.message).joined(separator: " · "))
        }
        if !events.recovered.isEmpty {
            let labels = events.recovered.map(\.label).joined(separator: "、")
            let body = events.recovered.contains { $0.key == "offline" } && events.recovered.count == 1
                ? "已恢复在线" : "\(labels) 已恢复正常"
            notify(id: "recovered-\(s.id.uuidString)-\(Int(Date().timeIntervalSince1970))",
                   title: s.name, body: body)
        }
    }

    // MARK: - 服务器增删 / 备份

    func deleteServer(_ server: ServerNode) {
        KeychainHelper.delete(key: server.tokenKeychainKey)
        servers.removeAll { $0.id == server.id }
        metrics[server.id] = nil
        history[server.id] = nil
        debouncers[server.id] = nil
        widgetServerIDs.removeAll { $0 == server.id }
        // 到期去重键是 expiry-<id>-<day>，只按 id 前缀过滤清不掉。
        alerted = alerted.filter { !$0.contains(server.id.uuidString) }
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: ["expiry-sched-\(server.id.uuidString)"])
        persistHistory()
        publishSnapshot()
    }

    /// 历史落盘统一走串行队列：清空/删台的写入排在刷新快照之后，
    /// 旧快照不会把已清掉的历史又写回来；编码也不堵主线程。
    private func persistHistory() {
        let snapshot = history
        Self.historyQueue.async {
            if snapshot.isEmpty {
                UserDefaults.standard.removeObject(forKey: "history")
            } else if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: "history")
            }
        }
    }

    func duplicateServer(_ server: ServerNode) {
        var copy = server
        copy.id = UUID()
        copy.name = server.name + " 副本"
        servers.append(copy)
        scheduleExpiryReminders()
    }

    func clearHistory() {
        history = [:]
        persistHistory()
    }

    var historyPointCount: Int { history.values.reduce(0) { $0 + $1.count } }

    func exportBackup() -> String {
        let backup = ConfigBackup(sites: sites, servers: servers,
                                  intervalSec: intervalSec, backgroundAlerts: backgroundAlerts,
                                  alertConfirmCount: alertConfirmCount)
        return (try? backup.jsonString()) ?? ""
    }

    /// 合并导入备份 JSON，返回给用户看的结果文案。
    func importBackup(_ text: String) -> String {
        // 粘贴上限 5MB：正常备份几十 KB，超大文本多半贴错了，
        // 不让它把解码和内存拖垮。
        guard text.utf8.count <= 5 * 1024 * 1024 else {
            return "导入失败：内容太大了（超过 5MB），确认贴的是 Nexus 备份 JSON"
        }
        do {
            let backup = try ConfigBackup.decode(from: text)
            guard !backup.servers.isEmpty || !backup.sites.isEmpty else {
                return "备份里没有站点或服务器，未导入"
            }
            // 数量封顶：5MB JSON 能塞几万台，导入后刷新/列表/历史
            // 全被拖垮；正常家庭规模远小于此。
            guard backup.servers.count <= 1000, backup.sites.count <= 100 else {
                return "导入失败：备份里站点/服务器太多（上限 100 个站点、1000 台服务器）"
            }
            var cleaned = backup
            cleaned.servers = backup.servers.map(Self.sanitized)
            let merged = cleaned.merged(into: sites, servers: servers)
            sites = merged.sites
            servers = merged.servers
            if let interval = backup.intervalSec, interval >= 1 {
                intervalSec = min(max(interval, 3), 300)
                restartTimer()
            }
            if let bg = backup.backgroundAlerts { backgroundAlerts = bg }
            if let count = backup.alertConfirmCount { alertConfirmCount = min(max(count, 1), 10) }
            scheduleExpiryReminders()
            publishSnapshot()
            return "导入完成：新增 \(merged.addedServers) 台服务器、\(merged.addedSites) 个站点，跳过重复 \(merged.skippedServers) 台"
        } catch {
            return "导入失败：不是有效的 Nexus 备份 JSON"
        }
    }

    /// 导入的配置可能来自旧版本/手改 JSON：端口、阈值、配额等钳回合法范围，
    /// 避免 Stepper 拿到越界值、告警阈值变成负数之类的问题。
    static func sanitized(_ server: ServerNode) -> ServerNode {
        var s = server
        s.name = s.name.trimmingCharacters(in: .whitespaces)
        if s.name.isEmpty { s.name = "未命名服务器" }
        s.port = min(max(s.port, 1), 65535)
        s.sshPort = min(max(s.sshPort, 1), 65535)
        // 阈值钳到编辑页 Stepper 的范围，越界值进 Stepper 会跳变；
        // NaN 比较全 false，要先挡 finite。
        func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
            v.isFinite ? min(max(v, lo), hi) : lo
        }
        s.cpuAlert = clamp(s.cpuAlert, 50, 100)
        s.memAlert = clamp(s.memAlert, 50, 100)
        s.diskAlert = clamp(s.diskAlert, 50, 100)
        s.swapAlert = clamp(s.swapAlert, 0, 100)
        s.loadAlert = clamp(s.loadAlert, 0, 64)
        s.latencyAlertMs = min(max(s.latencyAlertMs, 0), 5000)
        s.trafficQuotaGB = clamp(s.trafficQuotaGB, 0, 1_000_000)
        s.trafficResetDay = min(max(s.trafficResetDay, 1), 31)
        s.price = clamp(s.price, 0, 1_000_000_000)
        s.billingCycleDays = [30, 90, 180, 365, 730].contains(s.billingCycleDays)
            ? s.billingCycleDays : 30
        s.expiryRemindDays = min(max(s.expiryRemindDays, 0), 90)
        // 文本字段封顶：超长字符串进列表渲染/备份只会拖慢界面。
        s.name = String(s.name.prefix(200))
        s.host = String(s.host.prefix(512))
        s.url = String(s.url.prefix(2048))
        s.group = String(s.group.prefix(100))
        s.region = String(s.region.prefix(100))
        s.tags = String(s.tags.prefix(512))
        s.currency = String(s.currency.prefix(16))
        if s.sshAuthMethod != "key" { s.sshAuthMethod = "password" }
        return s
    }

    /// 到期前 N 天起每天提醒一次（按天去重）。
    func checkExpiry() {
        let day = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        for s in servers where s.alertsEnabled {
            // 过期超过 30 天就不再每天提醒（用户显然已处理或放弃），
            // 否则一台忘删的过期设备天天弹通知。
            guard let days = s.daysToExpiry, days <= s.expiryRemindDays,
                  days >= -30 else { continue }
            let key = "expiry-\(s.id.uuidString)-\(Int(day))"
            if alerted.contains(key) { continue }
            alerted.insert(key)
            let body = days < 0 ? "已过期 \(abs(days)) 天" : days == 0 ? "今天到期" : "还有 \(days) 天到期"
            notify(id: key, title: "\(s.name) 到期提醒", body: body)
        }
    }

    /// 提前排好到期日当天的本地通知，App 不打开也能提醒。
    func scheduleExpiryReminders() {
        let center = UNUserNotificationCenter.current()
        for s in servers {
            center.removePendingNotificationRequests(withIdentifiers: ["expiry-sched-\(s.id.uuidString)"])
            guard s.alertsEnabled, let date = s.expiryDate, date > Date() else { continue }
            let remind = Calendar.current.date(byAdding: .day, value: -max(s.expiryRemindDays, 0), to: date) ?? date
            // 提醒日上午 9 点触发；已经过了提醒日就不再排（checkExpiry 每天提醒一次），
            // 否则每次打开 App 都会在 1 分钟后又弹一次。
            var fire = Calendar.current.startOfDay(for: remind).addingTimeInterval(9 * 3600)
            if fire <= Date() {
                // 提醒日是今天但 9 点已过、且到期日还没到：今天稍后提醒一次即可，
                // 用固定时刻避免每次启动都重排到 1 分钟后。
                let todayFire = Calendar.current.startOfDay(for: Date()).addingTimeInterval(20 * 3600)
                guard Calendar.current.isDateInToday(remind), todayFire > Date() else { continue }
                fire = todayFire
            }
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let c = UNMutableNotificationContent()
            c.title = "\(s.name) 到期提醒"
            c.body = "到期日 \(date.formatted(date: .abbreviated, time: .omitted))"
            c.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: "expiry-sched-\(s.id.uuidString)", content: c, trigger: trigger))
        }
    }
}
