import Foundation
import UserNotifications
import WidgetKit

@MainActor final class ServerStore: ObservableObject {
    // didSet 只做落盘，不做 oldValue 全量比对：原 dataVersion
    // 派生缓存（HomeModel）已随总览页删除，比对 metrics 字典
    // （含 Tailscale peer 列表）纯属每轮刷新白扫一遍。
    @Published var sites: [Site] = [] { didSet { saveSites() } }
    @Published var currentSiteID: UUID? {
        didSet {
            UserDefaults.standard.set(currentSiteID?.uuidString, forKey: "currentSite")
        }
    }
    @Published var servers: [ServerNode] = [] { didSet { save() } }
    @Published var metrics: [UUID: Metrics] = [:]
    @Published var history: [UUID: [HistoryPoint]] = [:]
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
        // 当前配置按 id 建表：逐台 first(where:) 线性扫 + 全字段比对
        // 是 O(n²)，设备多时每轮刷新都白扫。
        let currentByID = Dictionary(servers.map { ($0.id, $0) },
                                     uniquingKeysWith: { first, _ in first })
        for server in targets {
            guard let result = results[server.id] else { continue }
            // 刷新期间被编辑/删除的服务器丢弃本轮结果，避免旧配置的指标
            // 盖掉新配置、或给已删服务器发告警。
            guard currentByID[server.id] == server else { continue }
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
        // siteServers/onlineCount 各算一次：旧版一轮里过滤三遍。
        let site = siteServers
        let snapshot = PulseSnapshot(updatedAt: Date(), siteName: currentSite?.name ?? "",
                      onlineCount: site.filter { metrics[$0.id]?.online == true }.count,
                      totalCount: site.count,
                      servers: site.map(widget), allServers: servers.map(widget))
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
