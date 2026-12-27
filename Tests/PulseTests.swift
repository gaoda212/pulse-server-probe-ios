import XCTest
@testable import Pulse

final class PulseTests: XCTestCase {
    func testParseCustom() {
        let d = #"{"cpu":42,"memory":61,"disk":70,"load1":0.5,"net_in":1024,"online":true}"#.data(using: .utf8)!
        let m = ProbeClient.parse(data: d, kind: .customJSON, host: "")
        XCTAssertEqual(m.cpu, 42)
        XCTAssertTrue(m.online)
    }
    func testParsePanelList() {
        let d = #"{"data":[{"name":"a","state":{"cpu":10,"mem_used":50,"mem_total":100}}]}"#.data(using: .utf8)!
        let m = ProbeClient.parse(data: d, kind: .customJSON, host: "a")
        XCTAssertEqual(m.memory, 50)
    }
    func testParseAgentFullMetrics() {
        // pulse-agent.py 新字段：累计流量 / Swap / 进程数
        let d = #"{"online":true,"cpu":12.3,"memory":61,"disk":70,"swap":8.5,"load1":0.5,"load5":0.4,"load15":0.3,"net_in":1024,"net_out":2048,"traffic_in":1073741824,"traffic_out":2147483648,"process_count":123,"uptime":86400,"hostname":"vps1","os":"Linux 6.1"}"#.data(using: .utf8)!
        let m = MetricsParser.parse(data: d, kind: .customJSON, host: "")
        XCTAssertEqual(m.swap, 8.5)
        XCTAssertEqual(m.processCount, 123)
        XCTAssertEqual(m.trafficTotal, 3221225472)
        XCTAssertEqual(m.load15, 0.3)
    }
    func testParseSwapPercentAndUsedTotal() {
        // 自己的 Agent 返回 0–100 百分比：0.25 是 0.25%，不能放大成 25%
        let frac = MetricsParser.parse(data: #"{"swap":0.25,"cpu":0.8,"memory":1}"#.data(using: .utf8)!,
                                       kind: .customJSON, host: "")
        XCTAssertEqual(frac.swap, 0.25)
        XCTAssertEqual(frac.cpu, 0.8)
        XCTAssertEqual(frac.memory, 1)
        let ratio = MetricsParser.parse(data: #"{"swap_used":30,"swap_total":120}"#.data(using: .utf8)!,
                                        kind: .customJSON, host: "")
        XCTAssertEqual(ratio.swap, 25)
    }
    func testParseLoadArray() {
        let m = MetricsParser.parse(data: #"{"load":[1.5,1.0,0.5]}"#.data(using: .utf8)!,
                                    kind: .customJSON, host: "")
        XCTAssertEqual(m.load1, 1.5)
        XCTAssertEqual(m.load5, 1.0)
        XCTAssertEqual(m.load15, 0.5)
    }
    func testParseOnlineNumber() {
        let m = MetricsParser.parse(data: #"{"online":0,"cpu":1}"#.data(using: .utf8)!,
                                    kind: .customJSON, host: "")
        XCTAssertFalse(m.online)
    }
    func testOldServerJSONStillDecodes() throws {
        let old = #"{"name":"old","host":"1.2.3.4","kind":"旧面板","url":"","token":"","port":22,"group":"默认","cpuAlert":90,"memAlert":90,"diskAlert":90,"alertsEnabled":true}"#
        let s = try JSONDecoder().decode(ServerNode.self, from: Data(old.utf8))
        XCTAssertEqual(s.name, "old")
        XCTAssertEqual(s.sshUser, "root")
        XCTAssertNil(s.expiryDate)
        XCTAssertEqual(s.trafficQuotaGB, 0)
        XCTAssertEqual(s.latencyAlertMs, 0)
        XCTAssertEqual(s.loadAlert, 0)
        XCTAssertEqual(s.swapAlert, 0)
    }
    func testOldHistoryJSONStillDecodes() throws {
        let old = #"{"cpu":10,"memory":20,"netIn":1,"netOut":2}"#
        let h = try JSONDecoder().decode(HistoryPoint.self, from: Data(old.utf8))
        XCTAssertEqual(h.disk, 0)
        XCTAssertEqual(h.latencyMs, 0)
    }
    func testExpiry() {
        var s = ServerNode(name: "vps")
        s.host = "example.com"
        s.expiryDate = Calendar.current.date(byAdding: .day, value: 3, to: Date())
        XCTAssertEqual(s.daysToExpiry, 3)
    }
    func testTrafficTotal() {
        var m = Metrics()
        XCTAssertNil(m.trafficTotal)
        m.trafficIn = 100
        m.trafficOut = 50
        XCTAssertEqual(m.trafficTotal, 150)
    }
    func testOwnAgentURLTrailingSlash() throws {
        var s = ServerNode(name: "agent")
        s.url = "example.com:9100/metrics/"
        // 自己的 agent 是明文 HTTP，没写协议时默认 http，不能默认 https 连不上
        XCTAssertEqual(try ProbeClient.url(s).absoluteString, "http://example.com:9100/metrics")
        // 只填主机：按 agent 默认 9100/metrics 拼
        s.url = ""
        s.host = "1.2.3.4"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString, "http://1.2.3.4:9100/metrics")
        s.host = "1.2.3.4:9200"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString, "http://1.2.3.4:9200/metrics")
        // query 里的尾斜杠不能截
        s.url = "http://1.2.3.4:9100/metrics?token=abc/"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString, "http://1.2.3.4:9100/metrics?token=abc/")
        s.host = ""
        // 非 JSON 响应算离线并给出可操作提示，不能装在线
        let notJSON = MetricsParser.parse(data: Data("<html>hi</html>".utf8),
                                          kind: .customJSON, host: "")
        XCTAssertFalse(notJSON.online)
        // 旧第三方类型迁移为自建 Agent，不丢服务器
        let old = try JSONDecoder().decode(ServerNode.self, from: Data(#"{"name":"old","kind":"旧面板"}"#.utf8))
        XCTAssertEqual(old.kind, .customJSON)
        XCTAssertEqual(ProbeKind.allCases.count, 3)
    }
    func testSearchMatchesGroupAndTokens() {
        var s = ServerNode(name: "tokyo-1")
        s.host = "1.2.3.4"
        s.group = "日本"
        XCTAssertTrue(ServerSearch.matches(s, query: "日本"))
        XCTAssertTrue(ServerSearch.matches(s, query: "tokyo 日本"))
        XCTAssertTrue(ServerSearch.matches(s, query: ""))
        XCTAssertFalse(ServerSearch.matches(s, query: "tokyo 德国"))
    }
    func testSortByCPUAndLatency() {
        var a = ServerNode(name: "a"), b = ServerNode(name: "b")
        a.host = "a.example.com"; b.host = "b.example.com"
        let metrics: [UUID: Metrics] = [
            a.id: Metrics(online: true, cpu: 10, latencyMs: 300),
            b.id: Metrics(online: true, cpu: 80, latencyMs: 50),
        ]
        XCTAssertEqual(ServerSort.cpu.sorted([a, b], metrics: metrics).first?.name, "b")
        XCTAssertEqual(ServerSort.latency.sorted([a, b], metrics: metrics).first?.name, "b")
        XCTAssertEqual(ServerSort.name.sorted([b, a], metrics: metrics).first?.name, "a")
    }
    func testGroupingEmptyGroupFallsToDefault() {
        var a = ServerNode(name: "a"); a.group = ""
        var b = ServerNode(name: "b"); b.group = "日本"
        let groups = ServerGrouping.groups([a, b])
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.contains { $0.name == "默认" && $0.servers.count == 1 })
    }
    func testValidation() {
        var s = ServerNode(name: "")
        XCTAssertFalse(s.validationIssues.isEmpty)
        s.name = "vps"
        s.kind = .tcpPing
        XCTAssertTrue(s.validationIssues.contains { $0.contains("主机") })
        s.host = "1.2.3.4"
        XCTAssertTrue(s.validationIssues.isEmpty)
        s.url = "ht tp://bad url"
        XCTAssertTrue(s.validationIssues.contains { $0.contains("URL") })
    }
    func testAlertEngine() {
        var s = ServerNode(name: "vps")
        s.host = "1.2.3.4"
        s.latencyAlertMs = 200
        s.loadAlert = 4
        s.swapAlert = 50
        let hot = Metrics(online: true, cpu: 95, load1: 6, swap: 80, latencyMs: 350)
        let msgs = AlertEngine.messages(server: s, metrics: hot)
        XCTAssertTrue(msgs.contains { $0.hasPrefix("CPU") })
        XCTAssertTrue(msgs.contains { $0.hasPrefix("延迟") })
        XCTAssertTrue(msgs.contains { $0.hasPrefix("负载") })
        XCTAssertTrue(msgs.contains { $0.hasPrefix("Swap") })
        // 离线只报离线
        XCTAssertEqual(AlertEngine.messages(server: s, metrics: Metrics(online: false, cpu: 99)),
                       ["离线"])
        // 关告警不报
        s.alertsEnabled = false
        XCTAssertTrue(AlertEngine.messages(server: s, metrics: hot).isEmpty)
    }
    func testHistoryPrune() {
        // 保留策略：30 天 / 最多 6000 点（与 UI、README 一致）
        let now = Date()
        let old = HistoryPoint(cpu: 1, memory: 1, netIn: 0, netOut: 0,
                               date: now.addingTimeInterval(-31 * 86400))
        let fresh = HistoryPoint(cpu: 2, memory: 2, netIn: 0, netOut: 0, date: now)
        XCTAssertEqual(HistoryPolicy.prune([old, fresh], now: now).count, 1)
        let many = (0..<6120).map {
            HistoryPoint(cpu: Double($0), memory: 0, netIn: 0, netOut: 0,
                         date: now.addingTimeInterval(Double($0)))
        }
        let pruned = HistoryPolicy.prune(many, now: now.addingTimeInterval(6120))
        XCTAssertEqual(pruned.count, HistoryPolicy.maxPoints)
        XCTAssertEqual(pruned.first?.cpu, 120)
    }
    func testBackupRoundTripAndMerge() throws {
        var site = Site()
        site.name = "家里"
        var server = ServerNode(name: "nas")
        server.host = "192.168.1.10"
        server.siteID = site.id
        server.expiryDate = Date(timeIntervalSince1970: 1_800_000_000)
        let backup = ConfigBackup(sites: [site], servers: [server], intervalSec: 60)
        let decoded = try ConfigBackup.decode(from: backup.jsonString())
        XCTAssertEqual(decoded.servers.first?.name, "nas")
        XCTAssertEqual(decoded.servers.first?.expiryDate, server.expiryDate)

        // 合并到空配置：新增 1 站点 1 服务器，id 换新、站点映射正确
        let merged = decoded.merged(into: [], servers: [])
        XCTAssertEqual(merged.addedSites, 1)
        XCTAssertEqual(merged.addedServers, 1)
        XCTAssertNotEqual(merged.servers.first?.id, server.id)
        XCTAssertEqual(merged.servers.first?.siteID, merged.sites.first?.id)

        // 再合并一次：全部重复跳过
        let again = decoded.merged(into: merged.sites, servers: merged.servers)
        XCTAssertEqual(again.addedServers, 0)
        XCTAssertEqual(again.skippedServers, 1)
    }
    func testFormatting() {
        XCTAssertEqual(pct(nil), "—")
        XCTAssertEqual(pct(42.6), "43%")
        XCTAssertEqual(rate(nil), "—")
        XCTAssertEqual(rate(0), "0 B/s")
        XCTAssertEqual(rate(2048), "2 KB/s")
        XCTAssertEqual(bytes(1073741824), "1.0 GB")
        XCTAssertEqual(formatUptime(90061), "1 天 1 小时")
        XCTAssertEqual(formatUptime(3661), "1 小时 1 分")
        XCTAssertEqual(formatUptime(nil), "—")
    }
    func testFriendlyError() {
        XCTAssertTrue(FriendlyError.httpStatus(401).contains("Token"))
        XCTAssertTrue(FriendlyError.httpStatus(404).contains("接口不存在"))
        XCTAssertEqual(FriendlyError.message(for: URLError(.timedOut)), "连接超时")
    }

    // MARK: - 告警防抖

    func testDebounceJitterDoesNotNotify() {
        var d = AlertDebouncer()
        let hot = [AlertIssue(key: "cpu", message: "CPU 95%")]
        XCTAssertTrue(d.process(issues: hot, confirmCount: 3).triggered.isEmpty)
        XCTAssertTrue(d.process(issues: hot, confirmCount: 3).triggered.isEmpty)
        // 抖一下恢复，计数清零
        XCTAssertTrue(d.process(issues: [], confirmCount: 3).recovered.isEmpty)
        XCTAssertTrue(d.process(issues: hot, confirmCount: 3).triggered.isEmpty)
        XCTAssertTrue(d.process(issues: hot, confirmCount: 3).triggered.isEmpty)
        // 连续第三次才通知，且只通知一次
        XCTAssertEqual(d.process(issues: hot, confirmCount: 3).triggered.count, 1)
        XCTAssertTrue(d.process(issues: hot, confirmCount: 3).triggered.isEmpty)
        // 恢复也要连续 3 次
        XCTAssertTrue(d.process(issues: [], confirmCount: 3).recovered.isEmpty)
        XCTAssertTrue(d.process(issues: hot, confirmCount: 3).recovered.isEmpty)
        XCTAssertTrue(d.process(issues: [], confirmCount: 3).recovered.isEmpty)
        XCTAssertTrue(d.process(issues: [], confirmCount: 3).recovered.isEmpty)
        XCTAssertEqual(d.process(issues: [], confirmCount: 3).recovered.first?.key, "cpu")
    }

    func testDebounceImmediateAndOfflineFreeze() {
        var d = AlertDebouncer()
        // N=1 立即通知（旧行为）
        let cpu = [AlertIssue(key: "cpu", message: "CPU 95%")]
        XCTAssertEqual(d.process(issues: cpu, confirmCount: 1).triggered.count, 1)
        // 离线期间不给 CPU 累计恢复
        let offline = [AlertIssue(key: "offline", message: "离线")]
        _ = d.process(issues: offline, confirmCount: 2)
        let second = d.process(issues: offline, confirmCount: 2)
        XCTAssertEqual(second.triggered.first?.key, "offline")
        XCTAssertTrue(second.recovered.isEmpty)
        // 回来且 CPU 正常：offline 与 cpu 各自累计恢复
        XCTAssertTrue(d.process(issues: [], confirmCount: 2).recovered.isEmpty)
        XCTAssertEqual(d.process(issues: [], confirmCount: 2).recovered.count, 2)
    }

    func testAlertIssueKeysStableAcrossValues() {
        var s = ServerNode(name: "vps")
        s.host = "1.2.3.4"
        let a = AlertEngine.issues(server: s, metrics: Metrics(online: true, cpu: 95))
        let b = AlertEngine.issues(server: s, metrics: Metrics(online: true, cpu: 99))
        XCTAssertEqual(a.map(\.key), b.map(\.key))
    }

    // MARK: - CSV

    func testHistoryCSV() {
        let point = HistoryPoint(cpu: 42, memory: 61, netIn: 1024, netOut: 2048,
                                 trafficIn: 100, trafficOut: 200, disk: 70, latencyMs: 12,
                                 date: Date(timeIntervalSince1970: 1_800_000_000))
        let csv = HistoryCSV.make(rows: [(serverName: "tokyo,1", points: [point])])
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.first, HistoryCSV.header)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].contains("\"tokyo,1\""))
        XCTAssertTrue(lines[1].contains(",42,61,70,1024,2048,100,200,12"))
        XCTAssertEqual(HistoryCSV.escape("a\"b"), "\"a\"\"b\"")
    }

    // MARK: - Widget 选择

    func testWidgetSelectionAndOldSnapshot() throws {
        let a = WidgetServer(id: "a", name: "A", online: true)
        let b = WidgetServer(id: "b", name: "B", online: false)
        let snap = PulseSnapshot(siteName: "s", onlineCount: 1, totalCount: 1,
                                 servers: [a], allServers: [a, b])
        XCTAssertEqual(snap.displayServers(selection: []).map(\.id), ["a"])
        XCTAssertEqual(snap.displayServers(selection: ["b", "a"]).map(\.id), ["b", "a"])
        XCTAssertEqual(snap.displayServers(selection: ["gone"]).map(\.id), ["a"])
        // 旧快照 JSON 没有 allServers 也能解
        let old = #"{"siteName":"s","onlineCount":1,"totalCount":1,"servers":[{"id":"a","name":"A","online":true}]}"#
        let decoded = try JSONDecoder().decode(PulseSnapshot.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.allServers.map(\.id), ["a"])
    }

    func testOldServerJSONSSHAuthDefault() throws {
        let old = #"{"name":"old","host":"1.2.3.4"}"#
        let s = try JSONDecoder().decode(ServerNode.self, from: Data(old.utf8))
        XCTAssertEqual(s.sshAuthMethod, "password")
        // 旧备份没有 alertConfirmCount
        let backup = try ConfigBackup.decode(from: #"{"sites":[],"servers":[]}"#)
        XCTAssertNil(backup.alertConfirmCount)
    }

    func testHistoryAndHardwareLogic() throws {
        var s = ServerNode(name: "tokyo")
        s.host = "1.2.3.4"; s.region = "JP"; s.tags = "主力,CN2"
        s.price = 60; s.currency = "CNY"; s.billingCycleDays = 365
        XCTAssertTrue(ServerSearch.matches(s, query: "JP CN2"))
        XCTAssertEqual(s.monthlyCost ?? 0, 60 * 30.0 / 365.0, accuracy: 0.001)
        XCTAssertEqual(s.priceText, "CNY 60.00/年")
        let old = try JSONDecoder().decode(ServerNode.self, from: Data(#"{"name":"old"}"#.utf8))
        XCTAssertEqual(old.region, ""); XCTAssertEqual(old.billingCycleDays, 30)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<200).map { i in
            HistoryPoint(cpu: Double(i % 100), memory: 50, netIn: Double(i), netOut: 0,
                         date: now.addingTimeInterval(Double(i - 200) * 60))
        }
        XCTAssertEqual(HistoryRange.h1.filter(points, now: now).count, 61)
        XCTAssertLessThanOrEqual(HistoryStats.aggregate(points, mode: .average).count, 120)
        XCTAssertLessThanOrEqual(HistoryStats.aggregate(points, mode: .p95).count, 120)
        XCTAssertEqual(HistoryStats.percentile([1, 2, 3, 100], 0.95), 100)
        XCTAssertEqual(HistoryPolicy.maxAgeDays, 30)

        let json = #"{"online":true,"cpu":10,"cpu_model":"EPYC","cpu_cores":4,"kernel":"6.8","arch":"x86_64","virtualization":"kvm","mem_used":100,"mem_total":200,"connections":7}"#
        let m = MetricsParser.parse(data: Data(json.utf8), kind: .customJSON, host: "")
        XCTAssertEqual(m.cpuModel, "EPYC"); XCTAssertEqual(m.cpuCores, 4)
        XCTAssertEqual(m.kernel, "6.8"); XCTAssertEqual(m.virtualization, "kvm")
        XCTAssertEqual(m.connections, 7)
    }

    func testUptimeDailyOnline() {
        let cal = Calendar.current
        let now = cal.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        func point(daysAgo: Int) -> HistoryPoint {
            HistoryPoint(cpu: 1, memory: 1, netIn: 0, netOut: 0,
                         date: cal.date(byAdding: .day, value: -daysAgo, to: now)!)
        }
        // 3 天前开始采样、昨天没采样：可用率 2/3，不是只数有点的天恒 100%
        let points = [point(daysAgo: 2), point(daysAgo: 0)]
        let daily = UptimeCalculator.dailyOnline(points: points, days: 90, now: now)
        XCTAssertEqual(daily.count, 90)
        XCTAssertNil(daily[0])          // 首次采样之前无数据
        XCTAssertEqual(daily[87], true)
        XCTAssertEqual(daily[88], false)
        XCTAssertEqual(daily[89], true)
        XCTAssertEqual(UptimeCalculator.rate(points: points, now: now) ?? 0, 2.0 / 3.0, accuracy: 0.001)
        XCTAssertNil(UptimeCalculator.rate(points: [], now: now))
    }

    // MARK: - IPv6 / URL / 排序 / 流量账期

    func testIPv6AndHostPortURLs() throws {
        var s = ServerNode(name: "v6")
        s.host = "2001:db8::1"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString,
                       "http://[2001:db8::1]:9100/metrics")
        s.host = "[2001:db8::1]:9200"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString,
                       "http://[2001:db8::1]:9200/metrics")
        s.host = "1.2.3.4:9200"
        XCTAssertEqual(ProbeURL.hostOnly("example.com:443"), "example.com")
        XCTAssertNil(ProbeURL.hostOnly("example.com/path"))
        XCTAssertNil(ProbeURL.authority("bad host"))
        // 非 http(s) 协议存不进去
        s.host = ""; s.url = "ftp://example.com/metrics"
        XCTAssertFalse(s.validationIssues.isEmpty)
        XCTAssertThrowsError(try ProbeClient.url(s))
    }

    func testSortOfflineLast() {
        var a = ServerNode(name: "a"), b = ServerNode(name: "b")
        a.host = "a.example.com"; b.host = "b.example.com"
        // a 离线但留着旧的高 CPU/低延迟，不能排前面
        let metrics: [UUID: Metrics] = [
            a.id: Metrics(online: false, cpu: 99, latencyMs: 1),
            b.id: Metrics(online: true, cpu: 10, latencyMs: 300),
        ]
        XCTAssertEqual(ServerSort.cpu.sorted([a, b], metrics: metrics).first?.name, "b")
        XCTAssertEqual(ServerSort.latency.sorted([a, b], metrics: metrics).first?.name, "b")
    }

    func testTrafficQuotaCycle() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
        }
        // 每月 1 日重置：3 月 15 日的账期从 3 月 1 日开始
        let now = date(2026, 3, 15)
        XCTAssertEqual(TrafficQuota.cycleStart(resetDay: 1, now: now, calendar: cal),
                       cal.startOfDay(for: date(2026, 3, 1)))
        // 每月 31 日重置：2 月钳到 28 日（2026 非闰年）
        XCTAssertEqual(TrafficQuota.cycleStart(resetDay: 31, now: date(2026, 3, 15),
                                               calendar: cal),
                       cal.startOfDay(for: date(2026, 2, 28)))
        let baseline = HistoryPoint(cpu: 0, memory: 0, netIn: 0, netOut: 0,
                                    trafficIn: 600, trafficOut: 400,
                                    date: date(2026, 2, 27))
        // 本期用量 = 当前累计 - 账期开始前基线
        XCTAssertEqual(TrafficQuota.cycleUsage(currentTotal: 1500, history: [baseline],
                                               resetDay: 1, now: now, calendar: cal), 500)
        // 没有基线返回 nil，不拿累计量冒充本期用量
        XCTAssertNil(TrafficQuota.cycleUsage(currentTotal: 1500, history: [],
                                             resetDay: 1, now: now, calendar: cal))
        // 重启后计数器变小：按当前累计量算
        XCTAssertEqual(TrafficQuota.cycleUsage(currentTotal: 200, history: [baseline],
                                               resetDay: 1, now: now, calendar: cal), 200)
        var server = ServerNode(name: "vps")
        server.trafficResetDay = 31
        XCTAssertEqual(server.daysToTrafficReset(now: date(2026, 2, 27), calendar: cal), 1)
    }

    func testParseTailscaleFromAgent() {
        let json = #"""
        {"online":true,"cpu":10,"tailscale":{
          "self":{"hostname":"nanopi-r2s","dns_name":"nanopi-r2s.tail1234.ts.net.",
                  "ips":["100.64.0.2","fd7a:115c:a1e0::2"],"os":"linux","online":true,
                  "exit_node":false},
          "peers":[
            {"hostname":"apple-tv","dns_name":"apple-tv.tail1234.ts.net",
             "ips":["100.64.0.3"],"os":"tvOS","online":true,"active":true,
             "relay":"","cur_addr":"192.168.5.8:41641","rx_bytes":1048576,
             "tx_bytes":2097152,"latency_ms":3.5,"exit_node":false},
            {"hostname":"vps","dns_name":"vps.tail1234.ts.net","ips":["100.64.0.4"],
             "os":"linux","online":true,"active":true,"relay":"hkg","cur_addr":"",
             "rx_bytes":0,"tx_bytes":0,"latency_ms":42,"exit_node":true},
            {"hostname":"old-mac","ips":["100.64.0.5"],"os":"macOS","online":false,
             "last_seen":"2026-12-20T10:00:00Z"}
          ]}}
        """#
        let m = MetricsParser.parse(data: Data(json.utf8), kind: .customJSON, host: "")
        let ts = m.tailscale
        XCTAssertNotNil(ts)
        XCTAssertEqual(ts?.source, "agent")
        XCTAssertEqual(ts?.totalCount, 4)
        XCTAssertEqual(ts?.onlineCount, 3)
        XCTAssertEqual(ts?.directCount, 1)
        XCTAssertEqual(ts?.relayedCount, 1)
        XCTAssertEqual(ts?.exitNodeCount, 1)
        XCTAssertEqual(ts?.selfPeer?.hostname, "nanopi-r2s")
        XCTAssertEqual(ts?.selfPeer?.dnsName, "nanopi-r2s.tail1234.ts.net")
        XCTAssertEqual(ts?.peers.first?.connectionText, "直连")
        XCTAssertEqual(ts?.peers.first?.rxBytes, 1048576)
        XCTAssertEqual(ts?.peers[1].connectionText, "DERP · hkg")
        XCTAssertNotNil(ts?.peers[2].lastSeen)
        // 没有 tailscale 字段时为 nil，页面走 API 备选/引导，不编造
        let plain = MetricsParser.parse(data: Data(#"{"cpu":1}"#.utf8),
                                        kind: .customJSON, host: "")
        XCTAssertNil(plain.tailscale)
    }
    func testParseTailscaleAPIDevices() {
        let json = #"""
        {"devices":[
          {"hostname":"nanopi-r2s","name":"nanopi-r2s.tail1234.ts.net",
           "addresses":["100.64.0.2"],"os":"linux","connectedToControl":true,
           "advertisedRoutes":["0.0.0.0/0","::/0"],
           "clientConnectivity":{"derp":"hkg",
             "latency":{"hkg":{"latencyMs":38.5},"sin":{"latencyMs":61}}}},
          {"hostname":"old-mac","name":"old-mac.tail1234.ts.net",
           "addresses":["100.64.0.5"],"os":"macOS","connectedToControl":false,
           "lastSeen":"2026-12-20T10:00:00Z"}
        ]}
        """#
        let ts = TailscaleAPIClient.parseDevices(data: Data(json.utf8))
        XCTAssertEqual(ts?.source, "api")
        XCTAssertEqual(ts?.totalCount, 2)
        XCTAssertEqual(ts?.onlineCount, 1)
        XCTAssertEqual(ts?.peers.first?.preferredDERP, "hkg")
        XCTAssertEqual(ts?.peers.first?.latencyMs, 38.5)
        XCTAssertEqual(ts?.peers.first?.exitNode, true)
        // API 没有直连/中继信息，不能冒充 DERP 中继
        XCTAssertEqual(ts?.relayedCount, 0)
        XCTAssertNotNil(ts?.peers[1].lastSeen)
        XCTAssertNil(TailscaleAPIClient.parseDevices(data: Data("{}".utf8)))
    }
    func testBackupStripsURLCredentials() throws {
        var server = ServerNode(name: "nas")
        server.url = "http://user:pass@192.168.1.10:9100/metrics?token=abc123&x=1"
        server.token = "secret-token"
        let json = try ConfigBackup(servers: [server]).jsonString()
        XCTAssertFalse(json.contains("abc123"))
        XCTAssertFalse(json.contains("secret-token"))
        XCTAssertFalse(json.contains("pass"))
        XCTAssertTrue(json.contains("x=1"))
        XCTAssertEqual(ConfigBackup.stripURLCredentials("https://example.com/metrics"),
                       "https://example.com/metrics")
    }
    func testParseCapsAndClamps() {
        let m = MetricsParser.parse(
            data: Data(#"{"mem_used":150,"mem_total":100,"hostname":"\#(String(repeating: "a", count: 900))"}"#.utf8),
            kind: .customJSON, host: "")
        XCTAssertEqual(m.memory, 100)
        XCTAssertEqual(m.hostname.count, 512)
    }
    func testAIEndpointPolicy() {
        XCTAssertTrue(AIClient.isEndpointAllowed(URL(string: "https://api.openai.com/v1")!))
        XCTAssertFalse(AIClient.isEndpointAllowed(URL(string: "http://api.example.com/v1")!))
        XCTAssertTrue(AIClient.isEndpointAllowed(URL(string: "http://192.168.1.10:11434/v1")!))
        XCTAssertTrue(AIClient.isEndpointAllowed(URL(string: "http://100.64.0.2:11434/v1")!))
        XCTAssertTrue(AIClient.isEndpointAllowed(URL(string: "http://localhost:11434/v1")!))
        XCTAssertFalse(AIClient.isEndpointAllowed(URL(string: "ftp://example.com")!))
    }
    func testBottomTabsAreSurgeR2STailscaleMCPSettings() {
        XCTAssertEqual(PulseTab.allCases.map(\.rawValue),
                       ["Surge", "R2S", "Tailscale", "MCP", "设置"])
    }
    func testCSVFormulaEscape() {
        XCTAssertEqual(HistoryCSV.escape("=cmd"), "'=cmd")
        XCTAssertEqual(HistoryCSV.escape("a,b"), "\"a,b\"")
        XCTAssertEqual(HistoryCSV.escape("normal"), "normal")
    }

    func testMCPCommandCatalogComplete() {
        // 与真实 tvOS Surge MCP tools/list 对齐：59 个、无重名、分组齐全。
        XCTAssertEqual(MCPCommandCatalog.all.count, 59)
        XCTAssertEqual(Set(MCPCommandCatalog.all.map(\.name)).count, 59)
        for group in MCPCommandCatalog.groups {
            XCTAssertTrue(MCPCommandCatalog.all.contains { $0.group == group }, group)
        }
        let stop = MCPCommandCatalog.all.first { $0.name == "stop_surge" }
        XCTAssertEqual(stop?.destructive, true)
        let mode = MCPCommandCatalog.all.first { $0.name == "set_outbound_mode" }
        XCTAssertEqual(mode?.params.first?.options, ["rule", "direct", "proxy"])
    }
    func testMCPResultRedaction() {
        let json = Data(#"{"password":"hunter2","nested":{"api_key":"abc"},"ok":"visible"}"#.utf8)
        let out = SurgeMCPStore.renderResult(json)
        XCTAssertFalse(out.contains("hunter2"))
        XCTAssertFalse(out.contains("abc"))
        XCTAssertTrue(out.contains("visible"))
        let profile = Data("Node = ss, example.com, 443, password=secret123".utf8)
        XCTAssertFalse(SurgeMCPStore.renderResult(profile).contains("secret123"))
    }

    func testSurgeTrafficSummary() {
        // Surge 流量只统计最近请求样本，负字节不抵扣。
        let summary = SurgeTrafficSummary(requests: [
            SurgeRequest(remoteHost: "a.example", failed: false, inBytes: 1000, outBytes: 200),
            SurgeRequest(remoteHost: "b.example", failed: true, inBytes: -5, outBytes: 50),
        ])
        XCTAssertEqual(summary.requestCount, 2)
        XCTAssertEqual(summary.failedCount, 1)
        XCTAssertEqual(summary.inBytes, 1000)
        XCTAssertEqual(summary.outBytes, 250)
        XCTAssertEqual(summary.totalBytes, 1250)
        XCTAssertEqual(SurgeTrafficSummary(requests: []).totalBytes, 0)
    }

    func testAuditHardening() {
        // 格式化异常值不崩
        XCTAssertEqual(pct(.nan), "—")
        XCTAssertEqual(pct(1e20), "100%")
        XCTAssertEqual(rate(.infinity), "0 B/s")
        XCTAssertEqual(bytes(-5), "0 B")
        XCTAssertNotEqual(formatUptime(1e20), "—")
        // 主机字段不许夹 userinfo/query（会把 token 发到别的 authority）
        XCTAssertNil(ProbeURL.authority("user@evil.example"))
        XCTAssertNil(ProbeURL.authority("host?x=1"))
        XCTAssertEqual(ProbeURL.authority("192.168.1.10:9100"), "192.168.1.10:9100")
        // 备份剥 fragment 与编码参数名
        let stripped = ConfigBackup.stripURLCredentials(
            "https://example.com/metrics?%74oken=abc&x=1#token=def")
        XCTAssertFalse(stripped.contains("abc"))
        XCTAssertFalse(stripped.contains("def"))
        XCTAssertTrue(stripped.contains("x=1"))
        // AI 明文 http 私网判断不能被域名前缀绕过
        XCTAssertFalse(AIClient.isEndpointAllowed(URL(string: "http://fd.evil.example/v1")!))
        XCTAssertFalse(AIClient.isEndpointAllowed(URL(string: "http://fe80.evil.example/v1")!))
        XCTAssertTrue(AIClient.isEndpointAllowed(URL(string: "http://[fd00::1]:11434/v1")!))
        // MCP 打码 Authorization/Bearer/引号值
        let auth = SurgeMCPStore.renderResult(
            Data("Authorization: Bearer abc123".utf8))
        XCTAssertFalse(auth.contains("abc123"))
        let quoted = SurgeMCPStore.renderResult(
            Data(#"{"password": "two words"}"#.utf8))
        XCTAssertFalse(quoted.contains("two words"))
        // Surge 流量溢出饱和不崩
        let summary = SurgeTrafficSummary(requests: [
            SurgeRequest(inBytes: Int64.max, outBytes: Int64.max),
            SurgeRequest(inBytes: Int64.max, outBytes: 1),
        ])
        XCTAssertEqual(summary.totalBytes, Int64.max)
        // 策略组去重+封顶
        let groups = SurgeMCPStore.sanitizedGroups([
            SurgePolicyGroup(name: "A", options: [
                SurgePolicyOption(name: "n1"), SurgePolicyOption(name: "n1")]),
            SurgePolicyGroup(name: "A"),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.options.count, 1)
        // 导入清洗钳到 UI 范围
        var bad = ServerNode(name: "x")
        bad.cpuAlert = .nan
        bad.trafficQuotaGB = 1e20
        bad.expiryRemindDays = 365
        let cleaned = ServerStore.sanitized(bad)
        XCTAssertEqual(cleaned.cpuAlert, 50)
        XCTAssertLessThanOrEqual(cleaned.trafficQuotaGB, 1_000_000)
        XCTAssertEqual(cleaned.expiryRemindDays, 90)
    }
}
