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
        let m = ProbeClient.parse(data: d, kind: .nezha, host: "a")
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
    func testParseSwapFractionAndUsedTotal() {
        let frac = MetricsParser.parse(data: #"{"swap":0.25}"#.data(using: .utf8)!,
                                       kind: .customJSON, host: "")
        XCTAssertEqual(frac.swap, 25)
        let ratio = MetricsParser.parse(data: #"{"swap_used":30,"swap_total":120}"#.data(using: .utf8)!,
                                        kind: .customJSON, host: "")
        XCTAssertEqual(ratio.swap, 25)
    }
    func testParseLoadArray() {
        let m = MetricsParser.parse(data: #"{"load":[1.5,1.0,0.5]}"#.data(using: .utf8)!,
                                    kind: .komari, host: "")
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
        let old = #"{"name":"old","host":"1.2.3.4","kind":"Komari","url":"","token":"","port":22,"group":"默认","cpuAlert":90,"memAlert":90,"diskAlert":90,"alertsEnabled":true}"#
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
    func testSSHCommandAndExpiry() {
        var s = ServerNode(name: "vps")
        s.host = "example.com"
        s.sshUser = "ubuntu"
        s.sshPort = 2222
        XCTAssertEqual(s.sshCommand, "ssh -p 2222 ubuntu@example.com")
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
    func testPanelURLTrailingSlash() throws {
        var s = ServerNode(name: "panel")
        s.kind = .komari
        s.url = "example.com/"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString, "https://example.com/api/nodes")
        s.kind = .nezha
        s.url = "https://example.com///"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString,
                       "https://example.com/api/v1/server/list")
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
        let now = Date()
        let old = HistoryPoint(cpu: 1, memory: 1, netIn: 0, netOut: 0,
                               date: now.addingTimeInterval(-8 * 86400))
        let fresh = HistoryPoint(cpu: 2, memory: 2, netIn: 0, netOut: 0, date: now)
        XCTAssertEqual(HistoryPolicy.prune([old, fresh], now: now).count, 1)
        let many = (0..<600).map {
            HistoryPoint(cpu: Double($0), memory: 0, netIn: 0, netOut: 0,
                         date: now.addingTimeInterval(Double($0)))
        }
        let pruned = HistoryPolicy.prune(many, now: now.addingTimeInterval(600))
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

    // MARK: - 面板发现导入

    func testPanelDiscoveryParseAndImportDedup() {
        let komari = #"{"data":[{"name":"tokyo","ipv4":"1.2.3.4","region":"JP","online":true},{"name":"osaka","ipv4":"5.6.7.8","online":false}]}"#
        let nodes = PanelDiscovery.parse(data: Data(komari.utf8), kind: .komari)
        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(nodes.first?.name, "osaka")
        XCTAssertEqual(nodes.last?.group, "JP")
        XCTAssertEqual(nodes.last?.online, true)

        let siteID = UUID()
        let first = PanelDiscovery.makeServers(nodes: nodes, kind: .komari,
                                               panelURL: "panel.example.com/", token: "tk",
                                               siteID: siteID, existing: [])
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(first.servers.first?.url, "https://panel.example.com")
        XCTAssertEqual(first.servers.first?.siteID, siteID)
        // 再导入一次全部去重
        let again = PanelDiscovery.makeServers(nodes: nodes, kind: .komari,
                                               panelURL: "https://panel.example.com/api/nodes",
                                               token: "tk", siteID: siteID, existing: first.servers)
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.skipped, 2)
    }

    func testPanelDiscoveryBeszelAndNezhaShapes() {
        let beszel = #"{"items":[{"name":"nas","host":"192.168.1.10","status":"up"}]}"#
        let b = PanelDiscovery.parse(data: Data(beszel.utf8), kind: .beszel)
        XCTAssertEqual(b.first?.host, "192.168.1.10")
        XCTAssertEqual(b.first?.online, true)
        let nezha = #"{"data":[{"name":"vps1","host":{"platform":"linux"},"state":{"cpu":10}}]}"#
        let n = PanelDiscovery.parse(data: Data(nezha.utf8), kind: .nezha)
        XCTAssertEqual(n.first?.name, "vps1")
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

    // MARK: - SSH wire / ANSI

    func testSSHWireEncoding() {
        XCTAssertEqual([UInt8](SSHWire.uint32(0x01020304)), [1, 2, 3, 4])
        XCTAssertEqual([UInt8](SSHWire.string("ab")), [0, 0, 0, 2, 0x61, 0x62])
        // mpint：最高位为 1 补 0x00，前导零去掉，全零为空
        XCTAssertEqual([UInt8](SSHWire.mpint(Data([0x80, 0x01]))), [0, 0, 0, 3, 0, 0x80, 0x01])
        XCTAssertEqual([UInt8](SSHWire.mpint(Data([0, 0, 0x7f]))), [0, 0, 0, 1, 0x7f])
        XCTAssertEqual([UInt8](SSHWire.mpint(Data([0, 0]))), [0, 0, 0, 0])
        for len in 0..<64 {
            let plain = SSHWire.plainPadding(payloadLength: len)
            XCTAssertGreaterThanOrEqual(plain, 4)
            XCTAssertEqual((4 + 1 + len + plain) % 8, 0)
            let gcm = SSHWire.gcmPadding(payloadLength: len)
            XCTAssertGreaterThanOrEqual(gcm, 4)
            XCTAssertEqual((1 + len + gcm) % 16, 0)
        }
        var reader = SSHReader(data: SSHWire.string("hi") + SSHWire.uint32(7) + SSHWire.boolean(true))
        XCTAssertEqual(reader.string(), "hi")
        XCTAssertEqual(reader.uint32(), 7)
        XCTAssertTrue(reader.boolean())
    }

    func testANSISanitize() {
        XCTAssertEqual(ANSITerminal.sanitize("\u{1B}[31mred\u{1B}[0m ok\r\nnext"), "red ok\nnext")
        XCTAssertEqual(ANSITerminal.sanitize("\u{1B}]0;title\u{07}prompt$ "), "prompt$ ")
        XCTAssertEqual(ANSITerminal.sanitize("abc\u{08}d"), "abd")
    }

    func testOldServerJSONSSHAuthDefault() throws {
        let old = #"{"name":"old","host":"1.2.3.4"}"#
        let s = try JSONDecoder().decode(ServerNode.self, from: Data(old.utf8))
        XCTAssertEqual(s.sshAuthMethod, "password")
        // 旧备份没有 alertConfirmCount
        let backup = try ConfigBackup.decode(from: #"{"sites":[],"servers":[]}"#)
        XCTAssertNil(backup.alertConfirmCount)
    }

    func testKomariParityLogic() throws {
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
        let m = MetricsParser.parse(data: Data(json.utf8), kind: .komari, host: "")
        XCTAssertEqual(m.cpuModel, "EPYC"); XCTAssertEqual(m.cpuCores, 4)
        XCTAssertEqual(m.kernel, "6.8"); XCTAssertEqual(m.virtualization, "kvm")
        XCTAssertEqual(m.connections, 7)
    }
}
