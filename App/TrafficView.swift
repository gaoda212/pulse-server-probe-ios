import SwiftUI
import Charts

/// 设备流量区：嵌在「设备」页里，不再单独列一个「流量」页。
///
/// 口径分清：这里是 R2S 等设备的 Agent 上报的网卡流量
/// （metrics 的 traffic_in/out 累计 + net_in/out 实时速率），
/// 不是 Surge 的代理流量；Surge 流量在 Surge 页的「Surge 流量」卡。
/// 排序、合计、每台账期用量整区只算一次，滑动不再逐行扫历史。
struct DeviceTrafficSection: View {
    @EnvironmentObject var store: ServerStore
    /// 全站近 1 小时速率曲线（HomeModel 算好传入，与设备列表同口径）。
    let networkPoints: [NetworkPoint]

    struct Row: Identifiable {
        let server: ServerNode
        let metrics: Metrics?
        /// 本账期用量（预计算）：row 求值时不再逐行扫整份历史。
        let cycleTotal: Double?
        /// 距下次流量重置天数（预计算，含日历运算）。
        let daysToReset: Int
        var id: UUID { server.id }
    }

    struct Model {
        var rows: [Row] = []
        var totalIn = 0.0
        var totalOut = 0.0
        var rateIn = 0.0
        var rateOut = 0.0
        var anyOnline = false
    }

    // 模型缓存：与 HomeModel 同口径，store.dataVersion 没变就复用，
    // body 反复求值（滑动、其它 Tab 发布）不再重排序/扫历史。
    // daysToReset 随日期变，缓存最多复用 60 秒。
    private struct CacheEntry {
        let storeID: ObjectIdentifier
        let version: Int
        let computedAt: Date
        let model: Model
    }
    @MainActor private static var cache: CacheEntry?

    @MainActor
    func makeModel() -> Model {
        let now = Date()
        if let entry = Self.cache,
           entry.storeID == ObjectIdentifier(store),
           entry.version == store.dataVersion,
           now.timeIntervalSince(entry.computedAt) < 60 {
            return entry.model
        }
        var model = Model()
        let sorted = ServerSort.traffic.sorted(store.siteServers, metrics: store.metrics)
        model.rows = sorted.map { server in
            let metrics = store.metrics[server.id]
            let history = store.history[server.id] ?? []
            return Row(
                server: server,
                metrics: metrics,
                // 没设配额就不扫历史算账期用量。
                cycleTotal: server.trafficQuotaGB > 0
                    ? TrafficQuota.cycleUsage(
                        currentTotal: metrics?.trafficTotal,
                        history: history,
                        resetDay: server.trafficResetDay)
                    : nil,
                daysToReset: server.daysToTrafficReset())
        }
        for row in model.rows {
            model.totalIn += row.metrics?.trafficIn ?? 0
            model.totalOut += row.metrics?.trafficOut ?? 0
            // 实时速率只算在线的，离线台的旧速率不能冒充当前流量。
            if row.metrics?.online == true {
                model.anyOnline = true
                model.rateIn += row.metrics?.netIn ?? 0
                model.rateOut += row.metrics?.netOut ?? 0
            }
        }
        Self.cache = CacheEntry(storeID: ObjectIdentifier(store),
                                version: store.dataVersion,
                                computedAt: now, model: model)
        return model
    }

    var body: some View {
        let model = makeModel()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("设备流量").font(.title3.bold())
                    Text("R2S 等设备的 Agent 上报 · 不是 Surge 流量")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("本站累计合计 \(bytes(model.totalIn + model.totalOut))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(online: model.anyOnline).equatable()
            }
            HStack(spacing: 8) {
                StatTile(title: "累计下行", value: bytes(model.totalIn)).equatable()
                StatTile(title: "累计上行", value: bytes(model.totalOut)).equatable()
            }
            HStack(spacing: 8) {
                StatTile(title: "实时下行", value: rate(model.rateIn)).equatable()
                StatTile(title: "实时上行", value: rate(model.rateOut)).equatable()
            }
            if networkPoints.count >= 2 {
                networkChart
            }
            if model.rows.isEmpty {
                Text("当前站点还没有设备，添加后这里显示每台的累计流量与配额。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Divider()
                // 本区是 LazyVStack 里的单个元素，行全建会抵消列表分页；
                // 按流量排序只展示前 30 台，合计仍按全部算。
                ForEach(Array(model.rows.prefix(30).enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    NavigationLink { DetailView(server: item.server) } label: {
                        row(item)
                    }
                    .buttonStyle(.plain)
                }
                if model.rows.count > 30 {
                    Text("只显示流量前 30 台（共 \(model.rows.count) 台），其余在下方设备列表看。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }

    private var networkChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("近 1 小时速率").font(.caption).foregroundStyle(.secondary)
            Chart(networkPoints) { point in
                LineMark(x: .value("时间", point.date),
                         y: .value("下行", point.inRate / 1048576))
                    .foregroundStyle(NexusPalette.cyan).interpolationMethod(.catmullRom)
                AreaMark(x: .value("时间", point.date),
                         y: .value("下行", point.inRate / 1048576))
                    .foregroundStyle(NexusPalette.cyan.opacity(0.16)).interpolationMethod(.catmullRom)
                LineMark(x: .value("时间", point.date),
                         y: .value("上行", point.outRate / 1048576))
                    .foregroundStyle(NexusPalette.indigo).interpolationMethod(.catmullRom)
            }
            .chartYAxisLabel("MB/s")
            .frame(height: 110)
        }
    }

    func row(_ row: Row) -> some View {
        let server = row.server
        let metrics = row.metrics
        // 配额比的是本账期用量（makeModel 预计算），不是开机累计量；
        // 没基线时 total 为 nil，进度条不画、文字如实说数据不足。
        let cycleTotal = row.cycleTotal
        let total = cycleTotal ?? 0
        let quota = server.trafficQuotaGB * 1073741824
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(metrics == nil ? Color.gray
                              : metrics?.online == true ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                Text(server.name).font(.headline).lineLimit(1)
                Spacer()
                Text(bytes(metrics?.trafficTotal)).font(.subheadline.bold()).monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.caption.bold()).foregroundStyle(.tertiary)
            }
            HStack(spacing: 12) {
                Label(bytes(metrics?.trafficIn), systemImage: "arrow.down")
                Label(bytes(metrics?.trafficOut), systemImage: "arrow.up")
                Spacer()
                Text("每月 \(server.trafficResetDay) 日重置 · 还有 \(row.daysToReset) 天")
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            if quota > 0, cycleTotal != nil {
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(total / quota > 0.9 ? Color.red
                                      : total / quota > 0.7 ? Color.orange : Color.green)
                                .frame(width: geo.size.width * min(total / quota, 1))
                        }
                    }
                    .frame(height: 6)
                    Text("本期已用 \(String(format: "%.1f", total / 1073741824)) / \(Int(server.trafficQuotaGB)) GB · 剩余 \(bytes(max(quota - total, 0)))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else if quota > 0 {
                Text("配额 \(Int(server.trafficQuotaGB)) GB · 本期用量数据不足（需要账期开始前的历史基线）")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
