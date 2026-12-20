import SwiftUI
import Charts
struct Glass: ViewModifier { func body(content:Content)->some View{ content.background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:20)).overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.25))) } }
extension View{ func glass()->some View{modifier(Glass())} }
func pct(_ v:Double?)->String{ v.map{"\(Int($0))%"} ?? "—" }
func rate(_ v:Double?)->String{ guard let v else{return "—"}; if v>1048576{return String(format:"%.1f MB/s",v/1048576)}; if v>1024{return String(format:"%.0f KB/s",v/1024)}; return "\(Int(v)) B/s" }
func bytes(_ v:Double?)->String{ guard let v else{return "—"}; if v>1073741824{return String(format:"%.1f GB",v/1073741824)}; if v>1048576{return String(format:"%.0f MB",v/1048576)}; if v>1024{return String(format:"%.0f KB",v/1024)}; return "\(Int(v)) B" }
struct ContentView: View {
 @EnvironmentObject var store:ServerStore
 @State private var editing:ServerNode?; @State private var adding=false; @State private var query=""
 var list:[ServerNode]{store.servers.filter{query.isEmpty||$0.name.localizedCaseInsensitiveContains(query)||$0.host.localizedCaseInsensitiveContains(query)}}
 var body:some View{
  TabView{
   NavigationStack{
    ScrollView{ VStack(spacing:14){
     summary
     if list.isEmpty{ empty }
     ForEach(list){ s in NavigationLink{DetailView(server:s)}label:{ServerCard(server:s,metrics:store.metrics[s.id])}.buttonStyle(.plain)
      .contextMenu{ Button("编辑"){editing=s}; Button("删除",role:.destructive){store.servers.removeAll{$0.id==s.id}} } }
    }.padding() }
    .navigationTitle("Pulse").searchable(text:$query,prompt:"搜索服务器")
    .toolbar{ ToolbarItem(placement:.topBarTrailing){ Button{adding=true}label:{Image(systemName:"plus.circle.fill").font(.title3)} }
     ToolbarItem(placement:.topBarLeading){ Button{Task{await store.refresh()}}label:{Image(systemName:"arrow.clockwise")} } }
    .refreshable{await store.refresh()}
   }.tabItem{Label("服务器",systemImage:"server.rack")}
   NavigationStack{ AlertsView() }.tabItem{Label("告警",systemImage:"bell.badge")}
   NavigationStack{ SettingsView() }.tabItem{Label("设置",systemImage:"gearshape")}
  }
  .sheet(isPresented:$adding){EditView(server:ServerNode(name:"新服务器")){store.servers.append($0)}}
  .sheet(item:$editing){ s in EditView(server:s){ v in if let i=store.servers.firstIndex(where:{$0.id==v.id}){store.servers[i]=v} } }
  .task{await store.refresh()}
 }
 var summary:some View{ HStack{ VStack(alignment:.leading){Text("\(store.onlineCount)/\(store.servers.count) 在线").font(.title2.bold());Text(store.refreshing ? "刷新中…" : "下拉刷新 · 每 \(Int(store.intervalSec)) 秒自动").foregroundStyle(.secondary).font(.caption)}; Spacer(); Image(systemName:"waveform.path.ecg").font(.largeTitle).foregroundStyle(.green) }.padding().glass() }
 var empty:some View{ VStack(spacing:10){Image(systemName:"server.rack").font(.largeTitle);Text("还没有服务器").bold();Text("点右上角 + 添加。支持自建 Agent、哪吒、Komari、Beszel、HTTP/TCP 探活。").multilineTextAlignment(.center).foregroundStyle(.secondary);Button("添加服务器"){adding=true}.buttonStyle(.borderedProminent)}.padding().glass() }
}
struct ServerCard: View {
 let server:ServerNode; let metrics:Metrics?
 var body:some View{ VStack(alignment:.leading,spacing:10){
  HStack{ Circle().fill(metrics?.online==true ? .green : .red).frame(width:10,height:10); Text(server.name).bold(); Spacer(); Text(server.kind.rawValue).font(.caption).foregroundStyle(.secondary) }
  Text(server.host.isEmpty ? server.url : server.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
  HStack(spacing:12){ mini("CPU",metrics?.cpu); mini("内存",metrics?.memory); mini("磁盘",metrics?.disk) }
  HStack{ Label(rate(metrics?.netIn),systemImage:"arrow.down"); Label(rate(metrics?.netOut),systemImage:"arrow.up"); Spacer(); if let l=metrics?.latencyMs{Text("\(Int(l)) ms").font(.caption)} }.font(.caption).foregroundStyle(.secondary)
  HStack{ Label(bytes(metrics?.trafficIn),systemImage:"arrow.down.circle"); Label(bytes(metrics?.trafficOut),systemImage:"arrow.up.circle"); Spacer(); Text("负载 \(metrics?.load1.map{String(format:"%.2f",$0)} ?? "—")").font(.caption) }.font(.caption).foregroundStyle(.secondary)
 }.padding().glass() }
 func mini(_ t:String,_ v:Double?)->some View{ VStack(alignment:.leading,spacing:4){ HStack{Text(t).font(.caption);Spacer();Text(pct(v)).font(.caption.bold())}; ProgressView(value:min(max((v ?? 0)/100,0),1)).tint((v ?? 0)>90 ? .red : (v ?? 0)>70 ? .orange : .green) }.frame(maxWidth:.infinity) }
}
struct DetailView: View {
 @EnvironmentObject var store:ServerStore; let server:ServerNode
 var m:Metrics?{store.metrics[server.id]}
 var body:some View{ ScrollView{ VStack(spacing:14){
  ServerCard(server:server,metrics:m)
  chart("CPU / 内存 %",store.history[server.id] ?? [])
  VStack(alignment:.leading,spacing:8){
   row("状态",m?.online==true ? "在线" : "离线"); row("负载",[m?.load1,m?.load5,m?.load15].map{$0.map{String(format:"%.2f",$0)} ?? "—"}.joined(separator:" / "))
   row("系统",m?.os.isEmpty==false ? m!.os : "—"); row("运行时间",m?.uptime.map{"\(Int($0/86400)) 天 \(Int($0.truncatingRemainder(dividingBy:86400)/3600)) 小时"} ?? "—")
   row("流量",bytes(m?.trafficIn)+" ↓ / "+bytes(m?.trafficOut)+" ↑"); row("Swap",pct(m?.swap)); row("进程/连接",m?.processCount.map{"\(Int($0))"} ?? "—"); row("延迟",m?.latencyMs.map{"\(Int($0)) ms"} ?? "—"); row("信息",m?.message.isEmpty==false ? m!.message : "—")
   row("更新",m?.updatedAt.formatted(date:.omitted,time:.standard) ?? "—")
  }.padding().glass()
 }.padding() }.navigationTitle(server.name).refreshable{await store.refresh()} }
 func row(_ a:String,_ b:String)->some View{ HStack{Text(a).foregroundStyle(.secondary);Spacer();Text(b)} }
 func chart(_ title:String,_ h:[HistoryPoint])->some View{ VStack(alignment:.leading){ Text(title).bold()
  if h.count<2{Text("刷新两次后显示曲线").foregroundStyle(.secondary).font(.caption)} else {
   Chart{ ForEach(h){ p in LineMark(x:.value("时间",p.date),y:.value("CPU",p.cpu)).foregroundStyle(.green); LineMark(x:.value("时间",p.date),y:.value("内存",p.memory)).foregroundStyle(.blue) } }
   .chartYScale(domain:0...100).frame(height:180) }
 }.padding().glass() }
}
struct EditView: View {
 @Environment(\.dismiss) var dismiss; @State var server:ServerNode; let save:(ServerNode)->Void
 var body:some View{ NavigationStack{ Form{
  Section("服务器"){ TextField("名称",text:$server.name); TextField("主机 / IP",text:$server.host); TextField("分组",text:$server.group)
   Picker("类型",selection:$server.kind){ ForEach(ProbeKind.allCases){Text($0.rawValue).tag($0)} } }
  Section("接口"){ TextField("URL（面板填域名即可，自动补接口）",text:$server.url).autocapitalization(.none); SecureField("Token / API Key（可选）",text:$server.token)
   Stepper("TCP 端口 \(server.port)",value:$server.port,in:1...65535) }
  Section("告警"){ Toggle("开启告警",isOn:$server.alertsEnabled)
   Stepper("CPU > \(Int(server.cpuAlert))%",value:$server.cpuAlert,in:50...100,step:5)
   Stepper("内存 > \(Int(server.memAlert))%",value:$server.memAlert,in:50...100,step:5)
   Stepper("磁盘 > \(Int(server.diskAlert))%",value:$server.diskAlert,in:50...100,step:5) }
 }.navigationTitle("编辑服务器").toolbar{ ToolbarItem(placement:.cancellationAction){Button("取消"){dismiss()}}; ToolbarItem(placement:.confirmationAction){Button("保存"){save(server);dismiss()}} } } }
}
struct AlertsView: View {
 @EnvironmentObject var store:ServerStore
 var body:some View{ List{ ForEach(store.servers){ s in HStack{ Image(systemName:store.metrics[s.id]?.online==true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(store.metrics[s.id]?.online==true ? .green : .red); VStack(alignment:.leading){Text(s.name);Text("CPU>\(Int(s.cpuAlert))% 内存>\(Int(s.memAlert))% 磁盘>\(Int(s.diskAlert))%").font(.caption).foregroundStyle(.secondary)}; Spacer(); Text(s.alertsEnabled ? "开" : "关").foregroundStyle(.secondary) } } }.navigationTitle("告警") }
}
struct SettingsView: View {
 @EnvironmentObject var store:ServerStore
 var body:some View{ Form{
  Section("刷新"){ Stepper("每 \(Int(store.intervalSec)) 秒",value:$store.intervalSec,in:10...300,step:10).onChange(of:store.intervalSec){_ in store.restartTimer()} }
  Section("开源致谢"){ Text("卡片布局与指标参考 Komari（komari-monitor/komari，MIT License，Copyright (c) 2025 Komari Moniter）。Pulse 为独立 iOS 客户端，可直连 Komari 面板 API。").font(.footnote) }
  Section("说明"){ Text("自建 Agent：服务器跑 agent/pulse-agent.py，App 类型选「自建 Agent JSON」，URL 填 http://服务器:9100/metrics。哪吒/Komari/Beszel 填面板域名和 Token 即可。详见仓库 docs/。").font(.footnote) }
 }.navigationTitle("设置") }
}
