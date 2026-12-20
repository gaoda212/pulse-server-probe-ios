import XCTest
@testable import Pulse
final class PulseTests: XCTestCase {
 func testParseCustom(){ let d=#"{"cpu":42,"memory":61,"disk":70,"load1":0.5,"net_in":1024,"online":true}"#.data(using:.utf8)!
  let m=ProbeClient.parse(data:d,kind:.customJSON,host:""); XCTAssertEqual(m.cpu,42); XCTAssertTrue(m.online) }
 func testParsePanelList(){ let d=#"{"data":[{"name":"a","state":{"cpu":10,"mem_used":50,"mem_total":100}}]}"#.data(using:.utf8)!
  let m=ProbeClient.parse(data:d,kind:.nezha,host:"a"); XCTAssertEqual(m.memory,50) }
}
