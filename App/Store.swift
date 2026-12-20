import Foundation
import UserNotifications
@MainActor final class ServerStore: ObservableObject {
 @Published var servers:[ServerNode]=[] { didSet{save()} }
 @Published var metrics:[UUID:Metrics]=[:]
 @Published var history:[UUID:[HistoryPoint]]=[:]
 @Published var refreshing=false
 @Published var intervalSec=30.0 { didSet{UserDefaults.standard.set(intervalSec,forKey:"interval")} }
 private var timer:Timer?; private var alerted:Set<String>=[]
 init(){
  if let d=UserDefaults.standard.data(forKey:"servers"),let v=try? JSONDecoder().decode([ServerNode].self,from:d){servers=v}
  if let d=UserDefaults.standard.data(forKey:"history"),let v=try? JSONDecoder().decode([UUID:[HistoryPoint]].self,from:d){history=v}
  intervalSec=UserDefaults.standard.double(forKey:"interval"); if intervalSec<10{intervalSec=30}
  UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]){_,_ in}
  restartTimer()
 }
 func save(){ if let d=try? JSONEncoder().encode(servers){UserDefaults.standard.set(d,forKey:"servers")} }
 func restartTimer(){ timer?.invalidate(); timer=Timer.scheduledTimer(withTimeInterval:intervalSec,repeats:true){[weak self]_ in Task{await self?.refresh()} } }
 func refresh() async {
  if refreshing{return}; refreshing=true; defer{refreshing=false}
  await withTaskGroup(of:(UUID,Metrics).self){ g in
   for s in servers { g.addTask{(s.id,await ProbeClient.fetch(s))} }
   for await (id,m) in g {
    metrics[id]=m
    var h=history[id] ?? []; h.append(HistoryPoint(cpu:m.cpu ?? 0,memory:m.memory ?? 0,netIn:m.netIn ?? 0,netOut:m.netOut ?? 0))
    if h.count>240{h.removeFirst(h.count-240)}; history[id]=h
    if let s=servers.first(where:{$0.id==id}){checkAlert(s,m)}
   }
  }
  if let d=try? JSONEncoder().encode(history){UserDefaults.standard.set(d,forKey:"history")}
 }
 func checkAlert(_ s:ServerNode,_ m:Metrics){
  guard s.alertsEnabled else{return}
  var msgs:[String]=[]
  if !m.online{msgs.append("离线")}
  if let v=m.cpu,v>s.cpuAlert{msgs.append("CPU \(Int(v))%")}
  if let v=m.memory,v>s.memAlert{msgs.append("内存 \(Int(v))%")}
  if let v=m.disk,v>s.diskAlert{msgs.append("磁盘 \(Int(v))%")}
  let key=s.id.uuidString+msgs.joined()
  if msgs.isEmpty{alerted=alerted.filter{!$0.hasPrefix(s.id.uuidString)};return}
  if alerted.contains(key){return}; alerted.insert(key)
  let c=UNMutableNotificationContent(); c.title=s.name; c.body=msgs.joined(separator:" · "); c.sound = .default
  UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:key,content:c,trigger:nil))
 }
 var onlineCount:Int{servers.filter{metrics[$0.id]?.online==true}.count}
}
