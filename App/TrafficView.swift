import SwiftUI
import Charts

struct TrafficView: View {
    @EnvironmentObject var store: ServerStore

    var totalIn: Double { store.siteServers.compactMap { store.metrics[$0.id]?.trafficIn }.reduce(0, +) }
    var totalOut: Double { store.siteServers.compactMap { store.metrics[$0.id]?.trafficOut }.reduce(0, +) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                summary
                ForEach(ServerSort.traffic.sorted(store.siteServers, metrics: store.metrics)) { s in row(s) }
                if store.siteServers.isEmpty {
                    Text("当前站点还没有服务器").foregroundStyle(.secondary).padding().glass()
                }
            }
            .padding()
        }
        .navigationTitle("流量")
        .refreshable { await store.refresh() }
    }

    var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本站累计").font(.headline)
            HStack {
                Label(bytes(totalIn), systemImage: "arrow.down.circle.fill")
                Spacer()
                Label(bytes(totalOut), systemImage: "arrow.up.circle.fill")
            }
            Text("合计 \(bytes(totalIn + totalOut))").foregroundStyle(.secondary).font(.caption)
        }
        .padding().glass()
    }

    func row(_ s: ServerNode) -> some View {
        let m = store.metrics[s.id]
        let total = m?.trafficTotal ?? 0
        let quota = s.trafficQuotaGB * 1073741824
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(m?.online == true ? Color.green : Color.red).frame(width: 9, height: 9)
                Text(s.name).bold()
                Spacer()
                Text(bytes(m?.trafficTotal)).font(.caption.bold())
            }
            HStack {
                Label(bytes(m?.trafficIn), systemImage: "arrow.down")
                Label(bytes(m?.trafficOut), systemImage: "arrow.up")
                Spacer()
                Text("每月 \(s.trafficResetDay) 日重置").font(.caption2)
            }
            .font(.caption).foregroundStyle(.secondary)
            if quota > 0 {
                ProgressView(value: min(total / quota, 1))
                    .tint(total / quota > 0.9 ? .red : total / quota > 0.7 ? .orange : .green)
                Text("已用 \(String(format: "%.1f", total / 1073741824)) / \(Int(s.trafficQuotaGB)) GB")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            rateChart(store.history[s.id] ?? [])
        }
        .padding().glass()
    }

    @ViewBuilder func rateChart(_ h: [HistoryPoint]) -> some View {
        if h.count >= 2 {
            Chart {
                ForEach(h) { p in
                    LineMark(x: .value("时间", p.date), y: .value("下行", p.netIn / 1048576))
                        .foregroundStyle(.green)
                    LineMark(x: .value("时间", p.date), y: .value("上行", p.netOut / 1048576))
                        .foregroundStyle(.blue)
                }
            }
            .frame(height: 90)
            Text("速率 MB/s（绿下行 · 蓝上行）").font(.caption2).foregroundStyle(.secondary)
        }
    }
}
