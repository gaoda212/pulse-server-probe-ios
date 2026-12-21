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
}
