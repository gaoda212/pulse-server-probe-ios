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
        // pulse-agent.py 字段：Swap / 进程数（累计流量已删，旧字段忽略）
        let d = #"{"online":true,"cpu":12.3,"memory":61,"disk":70,"swap":8.5,"load1":0.5,"load5":0.4,"load15":0.3,"net_in":1024,"net_out":2048,"traffic_in":1073741824,"traffic_out":2147483648,"process_count":123,"uptime":86400,"hostname":"vps1","os":"Linux 6.1"}"#.data(using: .utf8)!
        let m = MetricsParser.parse(data: d, kind: .customJSON, host: "")
        XCTAssertEqual(m.swap, 8.5)
        XCTAssertEqual(m.processCount, 123)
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
        let old = #"{"name":"old","host":"1.2.3.4","kind":"旧面板","url":"","token":"","port":22,"group":"默认","cpuAlert":90,"memAlert":90,"diskAlert":90,"alertsEnabled":true,"sshUser":"root","expiryDate":0,"trafficQuotaGB":100,"price":10}"#
        let s = try JSONDecoder().decode(ServerNode.self, from: Data(old.utf8))
        XCTAssertEqual(s.name, "old")
        XCTAssertEqual(s.host, "1.2.3.4")
    }
    func testOldHistoryJSONStillDecodes() throws {
        let old = #"{"cpu":10,"memory":20,"netIn":1,"netOut":2}"#
        let h = try JSONDecoder().decode(HistoryPoint.self, from: Data(old.utf8))
        XCTAssertEqual(h.disk, 0)
        XCTAssertEqual(h.latencyMs, 0)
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
        // URL 夹带 token 请求前剥掉，凭据只走钥匙串+请求头
        s.url = "http://1.2.3.4:9100/metrics?token=abc/"
        XCTAssertEqual(try ProbeClient.url(s).absoluteString, "http://1.2.3.4:9100/metrics")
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
        // cpu 超 100 的点清洗时钳到 100（图表数据防御）。
        XCTAssertEqual(pruned.first?.cpu, 100)
        // 同时间戳去重保留最后一点，未来点丢弃。
        let dup = HistoryPolicy.prune([
            HistoryPoint(cpu: 1, memory: 0, netIn: 0, netOut: 0, date: now),
            HistoryPoint(cpu: 2, memory: 0, netIn: 0, netOut: 0, date: now),
            HistoryPoint(cpu: 3, memory: 0, netIn: 0, netOut: 0,
                         date: now.addingTimeInterval(86400)),
        ], now: now)
        XCTAssertEqual(dup.count, 1)
        XCTAssertEqual(dup.first?.cpu, 2)
    }
    func testFormatting() {
        XCTAssertEqual(pct(nil), "—")
        XCTAssertEqual(pct(42.6), "43%")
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

    func testHistoryAndHardwareLogic() throws {
        var s = ServerNode(name: "tokyo")
        s.host = "1.2.3.4"; s.region = "JP"
        let old = try JSONDecoder().decode(ServerNode.self, from: Data(#"{"name":"old"}"#.utf8))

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

    // MARK: - IPv6 / URL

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

    func testParseTailscaleFromAgent() {
        let json = #"""
        {"online":true,"cpu":10,"tailscale":{
          "self":{"hostname":"nanopi-r2s","dns_name":"nanopi-r2s.tail1234.ts.net.",
                  "ips":["100.64.0.2","fd7a:115c:a1e0::2"],"os":"linux","online":true,
                  "exit_node":false},
          "peers":[
            {"hostname":"apple-tv","dns_name":"apple-tv.tail1234.ts.net",
             "ips":["100.64.0.3"],"os":"tvOS","online":true,"active":true,
             "relay":"","cur_addr":"192.0.2.8:41641","rx_bytes":1048576,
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
        XCTAssertEqual(ts?.totalCount, 4)
        XCTAssertEqual(ts?.selfPeer?.hostname, "nanopi-r2s")
        XCTAssertEqual(ts?.selfPeer?.dnsName, "nanopi-r2s.tail1234.ts.net")
        XCTAssertEqual(ts?.peers.first?.connectionText, "直连")
        XCTAssertEqual(ts?.peers.first?.rxBytes, 1048576)
        XCTAssertEqual(ts?.peers[1].connectionText, "DERP · hkg")
        XCTAssertNotNil(ts?.peers[2].lastSeen)
        // 没有 tailscale 字段时为 nil，页面走默认 Agent 源/引导，不编造
        let plain = MetricsParser.parse(data: Data(#"{"cpu":1}"#.utf8),
                                        kind: .customJSON, host: "")
        XCTAssertNil(plain.tailscale)
    }
    func testStripURLCredentials() {
        XCTAssertEqual(URLCredentials.stripURLCredentials(
            "http://user:pass@192.168.1.10:9100/metrics?token=abc123&x=1"),
            "http://192.168.1.10:9100/metrics?x=1")
        XCTAssertEqual(URLCredentials.stripURLCredentials("https://example.com/metrics"),
                       "https://example.com/metrics")
    }
    func testParseCapsAndClamps() {
        let m = MetricsParser.parse(
            data: Data(#"{"mem_used":150,"mem_total":100,"hostname":"\#(String(repeating: "a", count: 900))"}"#.utf8),
            kind: .customJSON, host: "")
        XCTAssertEqual(m.memory, 100)
        XCTAssertEqual(m.hostname.count, 512)
    }
    func testBottomTabsAreSurgeR2STailscaleMCPSettings() {
        XCTAssertEqual(PulseTab.allCases.map(\.rawValue),
                       ["Surge", "R2S", "Tailscale", "MCP", "设置"])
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

    func testAuditHardening() {
        // 格式化异常值不崩
        XCTAssertEqual(pct(.nan), "—")
        XCTAssertEqual(pct(1e20), "100%")
        XCTAssertEqual(bytes(-5), "0 B")
        XCTAssertNotEqual(formatUptime(1e20), "—")
        // 主机字段不许夹 userinfo/query（会把 token 发到别的 authority）
        XCTAssertNil(ProbeURL.authority("user@evil.example"))
        XCTAssertNil(ProbeURL.authority("host?x=1"))
        XCTAssertEqual(ProbeURL.authority("192.168.1.10:9100"), "192.168.1.10:9100")
        // 剥 fragment 与编码参数名
        let stripped = URLCredentials.stripURLCredentials(
            "https://example.com/metrics?%74oken=abc&x=1#token=def")
        XCTAssertFalse(stripped.contains("abc"))
        XCTAssertFalse(stripped.contains("def"))
        XCTAssertTrue(stripped.contains("x=1"))
        // MCP 打码 Authorization/Bearer/引号值
        let auth = SurgeMCPStore.renderResult(
            Data("Authorization: Bearer abc123".utf8))
        XCTAssertFalse(auth.contains("abc123"))
        let quoted = SurgeMCPStore.renderResult(
            Data(#"{"password": "two words"}"#.utf8))
        XCTAssertFalse(quoted.contains("two words"))
        // 策略组去重+封顶
        let groups = SurgeMCPStore.sanitizedGroups([
            SurgePolicyGroup(name: "A", options: [
                SurgePolicyOption(name: "n1"), SurgePolicyOption(name: "n1")]),
            SurgePolicyGroup(name: "A"),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.options.count, 1)
    }
    func testAuditRound2Hardening() throws {
        // 异常大数值封顶，不让界面 Int 转换崩溃
        let m = MetricsParser.parse(
            data: Data(#"{"online":true,"process_count":1e20,"cpu_cores":1e20,"connections":1e20,"load":[1e20,2,3]}"#.utf8),
            kind: .customJSON, host: "")
        XCTAssertLessThanOrEqual(m.processCount ?? 0, 9.0e15)
        XCTAssertLessThanOrEqual(m.cpuCores ?? 0, 9.0e15)
        XCTAssertLessThanOrEqual(m.load1 ?? 0, 1_000_000)
        // 字典形测速结果延迟同样钳制
        let results = try JSONDecoder().decode(
            SurgePolicyTestResultList.self, from: Data(#"{"node":1e20}"#.utf8))
        XCTAssertEqual(results.results.first?.latencyMs, 600_000)
        // MCP 人话时长异常值不崩
        XCTAssertTrue(SurgeMCPStore.renderResult(Data(#"{"uptime":1e20}"#.utf8)).contains("天"))
        // 旧告警阈值键忽略、端口钳制
        let server = try JSONDecoder().decode(
            ServerNode.self,
            from: Data(#"{\"name\":\"x\",\"cpuAlert\":1e20,\"port\":99999,\"latencyAlertMs\":-5}"#.utf8))
        XCTAssertEqual(server.port, 65535)
        let point = try JSONDecoder().decode(
            HistoryPoint.self,
            from: Data(#"{"cpu":1e20,"memory":50,"netIn":1e20,"netOut":0,"latencyMs":1e20}"#.utf8))
        XCTAssertEqual(point.cpu, 100)
        XCTAssertEqual(point.latencyMs, 600_000)
        // 聚合异常桶数不除零
        XCTAssertEqual(HistoryStats.aggregate([point], mode: .average, maxBuckets: 0).count, 1)
        XCTAssertNil(HistoryStats.percentile([1, 2], .nan))
        // MCP 参数中文名全覆盖
        for command in MCPCommandCatalog.all {
            for param in command.params {
                XCTAssertNotEqual(param.title, param.name, param.name)
            }
        }
    }

    func testResidualDeletionAndHardening() throws {
        // URL 凭据抽取：token 进字段、URL 剥干净
        let extracted = URLCredentials.extract(
            from: "http://192.168.5.10:9100/metrics?token=<redacted>&x=1")
        XCTAssertEqual(extracted.token, "abc")
        XCTAssertFalse(extracted.cleaned.contains("abc"))
        XCTAssertTrue(extracted.cleaned.contains("x=1"))
        let node = try JSONDecoder().decode(
            ServerNode.self,
            from: Data(#"{"name":"r","url":"http://192.168.5.10:9100/metrics?token=<redacted>"}"#.utf8))
        XCTAssertEqual(node.token, "abc")
        XCTAssertFalse(node.url.contains("abc"))
        // 公网 http 不带凭据，私网/tailnet/https 可以
        XCTAssertFalse(CredentialSafety.allowsCredential(URL(string: "http://example.com/metrics")!))
        XCTAssertFalse(CredentialSafety.allowsCredential(URL(string: "http://8.8.8.8/metrics")!))
        XCTAssertTrue(CredentialSafety.allowsCredential(URL(string: "https://example.com/metrics")!))
        XCTAssertTrue(CredentialSafety.allowsCredential(URL(string: "http://192.168.5.10:9100/metrics")!))
        XCTAssertTrue(CredentialSafety.allowsCredential(URL(string: "http://100.94.109.120:9100/metrics")!))
        XCTAssertTrue(CredentialSafety.allowsCredential(URL(string: "http://nanopi-r2s.taild49b3.ts.net:6171/v1/mcp")!))
        XCTAssertFalse(CredentialSafety.isPrivateHost("172.32.0.1"))
        XCTAssertTrue(CredentialSafety.isPrivateHost("172.31.0.1"))
        // 私网 IP 打头的公网域名不是私网，凭据不能发过去
        XCTAssertFalse(CredentialSafety.isPrivateHost("192.168.1.1.evil.example"))
        XCTAssertFalse(CredentialSafety.allowsCredential(
            URL(string: "http://10.0.0.1.evil.example/metrics")!))
        XCTAssertFalse(CredentialSafety.isPrivateHost("fdzz::1"))
        // R2S 精确匹配：.100 不是 .10，名字含 r2s 也不算
        XCTAssertTrue(HomeNetwork.isR2S(host: "192.168.5.10", url: "", name: "x"))
        XCTAssertFalse(HomeNetwork.isR2S(host: "192.168.5.100", url: "", name: "my-r2s-box"))
        XCTAssertTrue(HomeNetwork.isR2S(host: "", url: "http://100.94.109.120:9100/metrics", name: "x"))
        // MCP 工具错误文案打码
        let errData = Data(#"{"result":{"content":[{"type":"text","text":"password=hunter2"}],"isError":true}}"#.utf8)
        XCTAssertThrowsError(try SurgeMCPClient.extractToolJSON(from: errData)) { error in
            XCTAssertFalse(String(describing: error).contains("hunter2"))
        }
        // 逐元素容错：坏元素只丢一个
        let lossy = try JSONDecoder().decode(
            [LossyDecodable<ServerNode>].self,
            from: Data(#"[{"name":"a"},{"name":123},{"name":"b"}]"#.utf8))
        XCTAssertEqual(lossy.compactMap(\.value).map(\.name), ["a", "b"])
        // 历史全局上限
        let id = UUID()
        let many = (0..<25000).map {
            HistoryPoint(cpu: 1, memory: 1, netIn: 0, netOut: 0,
                         date: Date(timeIntervalSince1970: Double($0)))
        }
        let pruned = HistoryPolicy.pruneGlobal([id: many])
        XCTAssertEqual(pruned[id]?.count, HistoryPolicy.maxTotalPoints)
        // MCP 渲染敏感键内联打码、普通值可见
        let out = SurgeMCPStore.renderResult(
            Data(#"{"token":"abc","nested":{"password":"hunter2"},"ok":"visible"}"#.utf8))
        XCTAssertFalse(out.contains("abc"))
        XCTAssertFalse(out.contains("hunter2"))
        XCTAssertTrue(out.contains("visible"))
    }

    func testSecurityHardening() {
        // JSON 预扫描：深嵌套/海量节点在解析前拒绝，正常 JSON 放行
        let deep = Data((String(repeating: "{\"a\":", count: 200) + "1"
            + String(repeating: "}", count: 200)).utf8)
        XCTAssertFalse(JSONGuard.isSafe(deep))
        XCTAssertTrue(JSONGuard.isSafe(Data(#"{"a":[1,2,{"b":"}x"}]}"#.utf8)))
        // .lan/.home 不是保留后缀，公网 DNS 可解析，不发凭据
        XCTAssertFalse(CredentialSafety.isPrivateHost("nas.lan"))
        XCTAssertFalse(CredentialSafety.isPrivateHost("nas.home"))
        XCTAssertTrue(CredentialSafety.isPrivateHost("nas.local"))
        // 前导零八进制绕过：010.0.0.1 不是私网
        XCTAssertFalse(CredentialSafety.isPrivateHost("010.0.0.1"))
        XCTAssertFalse(CredentialSafety.isPrivateHost("0127.0.0.1"))
        XCTAssertTrue(CredentialSafety.isPrivateHost("10.0.0.1"))
        // ts.net http 不发凭据（Funnel 公网可解析），https 照常
        XCTAssertFalse(CredentialSafety.allowsCredential(
            URL(string: "http://x.tail1234.ts.net:6171/v1/mcp")!))
        XCTAssertTrue(CredentialSafety.allowsCredential(
            URL(string: "https://x.tail1234.ts.net:6171/v1/mcp")!))
        // 备份脱敏：明文 token 与 URL 夹带凭据都不进备份
        let raw = Data(#"[{"name":"a","token":"sekret","url":"http://h/m?token=sekret2"}]"#.utf8)
        let clean = String(decoding: StoredDataBackup.sanitized(raw), as: UTF8.self)
        XCTAssertFalse(clean.contains("sekret"))
        // 异常日期不生成天文 Date
        XCTAssertNil(MetricsParser.parseTailscaleDate(NSNumber(value: 1e20)))
        XCTAssertNotNil(MetricsParser.parseTailscaleDate(NSNumber(value: 1_700_000_000)))
    }
    func testRedactionAndPlaintextLAN() {
        let uuid = "123e4567-e89b-12d3-a456-426614174000"
        XCTAssertFalse(SurgeMCPStore.redactText("uuid=\(uuid)").contains(uuid))
        XCTAssertFalse(SurgeMCPStore.redactText("node \(uuid) end").contains(uuid))
        XCTAssertFalse(SurgeMCPStore.redactText("username=alice").contains("alice"))
        XCTAssertTrue(CredentialSafety.isPlaintextLAN(
            URL(string: "http://192.168.5.10:9100/metrics")!))
        XCTAssertFalse(CredentialSafety.isPlaintextLAN(
            URL(string: "http://100.94.109.120:9100/metrics")!))
        XCTAssertFalse(CredentialSafety.isPlaintextLAN(
            URL(string: "https://192.168.5.10:9100/metrics")!))
    }
}
