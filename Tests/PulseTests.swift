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
    func testOldServerJSONStillDecodes() throws {
        let old = #"{"name":"old","host":"1.2.3.4","kind":"Komari","url":"","token":"","port":22,"group":"默认","cpuAlert":90,"memAlert":90,"diskAlert":90,"alertsEnabled":true}"#
        let s = try JSONDecoder().decode(ServerNode.self, from: Data(old.utf8))
        XCTAssertEqual(s.name, "old")
        XCTAssertEqual(s.sshUser, "root")
        XCTAssertNil(s.expiryDate)
        XCTAssertEqual(s.trafficQuotaGB, 0)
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
}
