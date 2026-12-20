import Foundation
import UserNotifications
import WidgetKit

@MainActor final class ServerStore: ObservableObject {
    @Published var sites: [Site] = [] { didSet { saveSites() } }
    @Published var currentSiteID: UUID? {
        didSet { UserDefaults.standard.set(currentSiteID?.uuidString, forKey: "currentSite") }
    }
    @Published var servers: [ServerNode] = [] { didSet { save() } }
    @Published var metrics: [UUID: Metrics] = [:]
    @Published var history: [UUID: [HistoryPoint]] = [:]
    @Published var refreshing = false
    @Published var intervalSec = 30.0 { didSet { UserDefaults.standard.set(intervalSec, forKey: "interval") } }
    @Published var backgroundAlerts = true {
        didSet { UserDefaults.standard.set(backgroundAlerts, forKey: "bgAlerts") }
    }
    private var timer: Timer?
    private var alerted: Set<String> = []

    init() {
        if let d = UserDefaults.standard.data(forKey: "sites"),
           let v = try? JSONDecoder().decode([Site].self, from: d), !v.isEmpty { sites = v }
        if sites.isEmpty { sites = [Site()] }
        if let s = UserDefaults.standard.string(forKey: "currentSite"), let u = UUID(uuidString: s),
           sites.contains(where: { $0.id == u }) { currentSiteID = u } else { currentSiteID = sites.first?.id }
        if let d = UserDefaults.standard.data(forKey: "servers"),
           let v = try? JSONDecoder().decode([ServerNode].self, from: d) { servers = v }
        // 旧数据迁移到默认站点
        let fallback = sites.first?.id
        for i in servers.indices where servers[i].siteID == nil { servers[i].siteID = fallback }
        if let d = UserDefaults.standard.data(forKey: "history"),
           let v = try? JSONDecoder().decode([UUID: [HistoryPoint]].self, from: d) { history = v }
        intervalSec = UserDefaults.standard.double(forKey: "interval")
        if intervalSec < 10 { intervalSec = 30 }
        if UserDefaults.standard.object(forKey: "bgAlerts") != nil {
            backgroundAlerts = UserDefaults.standard.bool(forKey: "bgAlerts")
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        restartTimer()
        scheduleExpiryReminders()
    }

    var currentSite: Site? { sites.first { $0.id == currentSiteID } ?? sites.first }
    var siteServers: [ServerNode] {
        guard let id = currentSite?.id else { return servers }
        return servers.filter { $0.siteID == id }
    }
    var onlineCount: Int { siteServers.filter { metrics[$0.id]?.online == true }.count }

    func save() {
        if let d = try? JSONEncoder().encode(servers) { UserDefaults.standard.set(d, forKey: "servers") }
    }
    func saveSites() {
        if let d = try? JSONEncoder().encode(sites) { UserDefaults.standard.set(d, forKey: "sites") }
    }
    func addSite(name: String, baseURL: String, token: String) {
        let site = Site(name: name.isEmpty ? "站点 \(sites.count + 1)" : name, baseURL: baseURL, token: token)
        sites.append(site)
        currentSiteID = site.id
    }
    func deleteSite(_ site: Site) {
        guard sites.count > 1 else { return }
        servers.removeAll { $0.siteID == site.id }
        sites.removeAll { $0.id == site.id }
        if currentSiteID == site.id { currentSiteID = sites.first?.id }
    }

    func restartTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: intervalSec, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    /// 前台定时与后台 BGAppRefresh 共用。后台时只刷当前站点，省电。
    func refresh(background: Bool = false) async {
        if refreshing { return }
        refreshing = true
        defer { refreshing = false }
        let targets = background ? siteServers : servers
        await withTaskGroup(of: (UUID, Metrics).self) { g in
            for s in targets { g.addTask { (s.id, await ProbeClient.fetch(s)) } }
            for await (id, m) in g {
                metrics[id] = m
                var h = history[id] ?? []
                h.append(HistoryPoint(cpu: m.cpu ?? 0, memory: m.memory ?? 0,
                                      netIn: m.netIn ?? 0, netOut: m.netOut ?? 0,
                                      trafficIn: m.trafficIn ?? 0, trafficOut: m.trafficOut ?? 0))
                if h.count > 240 { h.removeFirst(h.count - 240) }
                history[id] = h
                if let s = servers.first(where: { $0.id == id }) { checkAlert(s, m) }
            }
        }
        if let d = try? JSONEncoder().encode(history) { UserDefaults.standard.set(d, forKey: "history") }
        checkExpiry()
        publishSnapshot()
    }

    func publishSnapshot() {
        let list = siteServers.map { s in
            WidgetServer(id: s.id.uuidString, name: s.name,
                         online: metrics[s.id]?.online == true,
                         cpu: metrics[s.id]?.cpu, memory: metrics[s.id]?.memory,
                         disk: metrics[s.id]?.disk, daysToExpiry: s.daysToExpiry)
        }
        PulseSnapshot(updatedAt: Date(), siteName: currentSite?.name ?? "",
                      onlineCount: onlineCount, totalCount: siteServers.count, servers: list).save()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func notify(id: String, title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    func checkAlert(_ s: ServerNode, _ m: Metrics) {
        guard s.alertsEnabled else { return }
        var msgs: [String] = []
        if !m.online { msgs.append("离线") }
        if let v = m.cpu, v > s.cpuAlert { msgs.append("CPU \(Int(v))%") }
        if let v = m.memory, v > s.memAlert { msgs.append("内存 \(Int(v))%") }
        if let v = m.disk, v > s.diskAlert { msgs.append("磁盘 \(Int(v))%") }
        if s.trafficQuotaGB > 0, let total = m.trafficTotal {
            let usedGB = total / 1073741824
            if usedGB > s.trafficQuotaGB { msgs.append("流量超额 \(String(format: "%.1f", usedGB))/\(Int(s.trafficQuotaGB)) GB") }
            else if usedGB > s.trafficQuotaGB * 0.9 { msgs.append("流量已用 90%") }
        }
        let key = s.id.uuidString + msgs.joined()
        if msgs.isEmpty {
            alerted = alerted.filter { !$0.hasPrefix(s.id.uuidString) }
            return
        }
        if alerted.contains(key) { return }
        alerted.insert(key)
        notify(id: key, title: s.name, body: msgs.joined(separator: " · "))
    }

    /// 到期前 N 天起每天提醒一次（按天去重）。
    func checkExpiry() {
        let day = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        for s in servers where s.alertsEnabled {
            guard let days = s.daysToExpiry, days <= s.expiryRemindDays else { continue }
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
            let fire = max(remind, Date().addingTimeInterval(60))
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
