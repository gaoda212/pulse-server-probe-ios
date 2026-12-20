import Foundation
enum ProbeKind: String, Codable, CaseIterable, Identifiable {
 case customJSON="自建 Agent JSON", nezha="哪吒面板", komari="Komari", beszel="Beszel", httpPing="HTTP 探活", tcpPing="TCP 探活"
 var id:String{rawValue}
}
struct ServerNode: Identifiable, Codable, Equatable {
 var id=UUID(); var name=""; var host=""; var kind:ProbeKind = .customJSON
 var url=""; var token=""; var port=22; var group="默认"
 var cpuAlert=90.0; var memAlert=90.0; var diskAlert=90.0; var alertsEnabled=true
}
struct Metrics: Codable, Equatable {
 var online=false; var cpu:Double?; var memory:Double?; var disk:Double?
 var load1:Double?; var load5:Double?; var load15:Double?
 var netIn:Double?; var netOut:Double?; var trafficIn:Double?; var trafficOut:Double?; var swap:Double?; var processCount:Double?; var uptime:Double?; var latencyMs:Double?
 var os=""; var message=""; var updatedAt=Date()
}
struct HistoryPoint: Identifiable, Codable { var id=UUID(); var date=Date(); var cpu:Double; var memory:Double; var netIn:Double; var netOut:Double }
