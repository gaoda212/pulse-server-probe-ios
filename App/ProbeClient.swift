import Foundation
import Network
enum ProbeClient {
 static func fetch(_ s:ServerNode) async -> Metrics {
  let start=Date()
  do {
   switch s.kind {
   case .tcpPing: try await tcp(host:s.host,port:s.port); return Metrics(online:true,latencyMs:Date().timeIntervalSince(start)*1000,updatedAt:Date())
   case .httpPing:
    var r=URLRequest(url:try url(s)); r.timeoutInterval=10; let (_,resp)=try await URLSession.shared.data(for:r)
    let code=(resp as? HTTPURLResponse)?.statusCode ?? 0
    return Metrics(online:(200..<500).contains(code),latencyMs:Date().timeIntervalSince(start)*1000,message:"HTTP \(code)",updatedAt:Date())
   default:
    var r=URLRequest(url:try url(s)); r.timeoutInterval=12
    if !s.token.isEmpty { r.setValue("Bearer \(s.token)",forHTTPHeaderField:"Authorization"); r.setValue(s.token,forHTTPHeaderField:"X-API-Key") }
    let (data,resp)=try await URLSession.shared.data(for:r)
    guard let code=(resp as? HTTPURLResponse)?.statusCode,(200..<300).contains(code) else { throw URLError(.badServerResponse) }
    var m=parse(data:data,kind:s.kind,host:s.host); m.latencyMs=Date().timeIntervalSince(start)*1000; m.updatedAt=Date(); return m
   }
  } catch { return Metrics(online:false,message:error.localizedDescription,updatedAt:Date()) }
 }
 static func url(_ s:ServerNode) throws -> URL {
  var text=s.url.trimmingCharacters(in:.whitespaces)
  if text.isEmpty { text="https://\(s.host)" }
  if !text.contains("://") { text="https://"+text }
  // 面板只填域名时自动补常见接口
  if s.kind == .nezha && !text.contains("/api/") { text += "/api/v1/server/list" }
  if s.kind == .komari && !text.contains("/api/") { text += "/api/nodes" }
  if s.kind == .beszel && !text.contains("/api/") { text += "/api/collections/systems/records" }
  guard let u=URL(string:text) else { throw URLError(.badURL) }; return u
 }
 static func tcp(host:String,port:Int) async throws {
  try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,Error>) in
   let conn=NWConnection(host:NWEndpoint.Host(host),port:NWEndpoint.Port(rawValue:UInt16(clamping:port)) ?? 22,using:.tcp)
   let box=ResumeBox(c)
   conn.stateUpdateHandler={ st in switch st { case .ready: box.resume(); conn.cancel(); case .failed(let e): box.resume(e); conn.cancel(); default: break } }
   conn.start(queue:.global())
   DispatchQueue.global().asyncAfter(deadline:.now()+8){ box.resume(URLError(.timedOut)); conn.cancel() }
  }
 }
 // 宽松 JSON 解析：兼容自建 agent、哪吒、Komari、Beszel 常见字段名
 static func parse(data:Data,kind:ProbeKind,host:String)->Metrics {
  guard let obj=try? JSONSerialization.jsonObject(with:data) else { return Metrics(online:true,message:"已连通（非 JSON）") }
  let dicts=collect(obj)
  // 面板多节点时按 host/name 匹配，匹配不到取第一个
  let d=dicts.first{ str($0,["name","host","hostname","ipv4","ip"]).localizedCaseInsensitiveContains(host) && !host.isEmpty } ?? dicts.first ?? [:]
  func n(_ keys:[String])->Double?{ num(d,keys) }
  var cpu=n(["cpu","cpu_percent","cpuPercent","cpu_usage"])
  if let c=cpu,c<=1 { cpu=c*100 }
  var mem=n(["memory","mem","memory_percent","memPercent","memoryPercent"])
  if mem==nil,let used=n(["mem_used","memory_used","memUsed","ram_used","used"]),let total=n(["mem_total","memory_total","memTotal","ram_total","total"]),total>0 { mem=used/total*100 }
  if let m=mem,m<=1 { mem=m*100 }
  var disk=n(["disk","disk_percent","diskPercent"])
  if disk==nil,let used=n(["disk_used","diskUsed"]),let total=n(["disk_total","diskTotal"]),total>0 { disk=used/total*100 }
  if let v=disk,v<=1 { disk=v*100 }
  let online:Bool
  if let b=d["online"] as? Bool { online=b }
  else if let b=d["is_online"] as? Bool { online=b }
  else if let st=str(d,["status"]).lowercased(),!st.isEmpty { online=["up","online","running","ok"].contains(st) }
  else { online=true }
  return Metrics(online:online,cpu:cpu,memory:mem,disk:disk,
   load1:n(["load1","load_1","load"]),load5:n(["load5","load_5"]),load15:n(["load15","load_15"]),
   netIn:n(["net_in","network_in","netIn","rx","download","in_speed","down","recv_speed"]),netOut:n(["net_out","network_out","netOut","tx","upload","out_speed","up","send_speed"]),trafficIn:n(["traffic_in","total_in","net_total_in","rx_total","download_total","totalDown","traffic_down"]),trafficOut:n(["traffic_out","total_out","net_total_out","tx_total","upload_total","totalUp","traffic_up"]),swap:n(["swap","swap_percent","swapPercent"]),processCount:n(["process","process_count","processes","tcp","connections"]),
   uptime:n(["uptime","up_time"]),os:str(d,["os","platform","system"]),message:str(d,["message","msg"]))
 }
 static func collect(_ o:Any)->[[String:Any]] {
  if let d=o as? [String:Any] {
   for k in ["data","servers","nodes","items","result","list"] { if let v=d[k] { let r=collect(v); if !r.isEmpty { return r } } }
   // 哪吒 state/host 嵌套合并
   var merged=d
   for k in ["state","host","info","stats","metrics","ram","memory_info","disk_info","network","cpu_info","load_info","swap_info"] { if let sub=d[k] as? [String:Any] { for (a,b) in sub where merged[a]==nil { merged[a]=b } } }
   return [merged]
  }
  if let a=o as? [Any] { return a.flatMap{collect($0)} }
  return []
 }
 static func num(_ d:[String:Any],_ keys:[String])->Double? {
  for k in keys { if let v=d[k] as? NSNumber { return v.doubleValue }; if let s=d[k] as? String,let v=Double(s) { return v } }
  return nil
 }
 static func str(_ d:[String:Any],_ keys:[String])->String { for k in keys { if let s=d[k] as? String { return s } }; return "" }
}
final class ResumeBox {
 private var c:CheckedContinuation<Void,Error>?; private let lock=NSLock()
 init(_ c:CheckedContinuation<Void,Error>){self.c=c}
 func resume(_ e:Error?=nil){ lock.lock(); let cc=c; c=nil; lock.unlock(); if let e { cc?.resume(throwing:e) } else { cc?.resume() } }
}
