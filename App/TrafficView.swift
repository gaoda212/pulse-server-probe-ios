import SwiftUI
import Charts

/// 流量页：本站总览（玻璃）+ 每台流量卡（平涂、懒加载）。
/// 排序、合计、每台曲线抽稀整页只算一次，滑动不再逐行扫历史。
struct TrafficView: View {
    @EnvironmentObject var store: ServerStore

    struct Row: Identifiable {
        let server: ServerNode
        let metrics: Metrics?
        let chartPoints: [HistoryPoint]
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
    // body 反复求值（滑动、其它 Tab 发布）不再重排序/抽稀/扫历史。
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
                chartPoints: Self.downsample(history, limit: 48),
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

    /// 曲线抽稀到至多 limit 个点：历史再多，Chart 绘制成本恒定。
    static func downsample(_ points: [HistoryPoint], limit: Int) -> [HistoryPoint] {
        guard points.count > limit, limit > 1 else { return points }
        let step = Double(points.count - 1) / Double(limit - 1)
        return (0..<limit).map { points[Int((Double($0) * step).rounded())] }
    }

    var body: some View {
        let model = makeModel()
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                summary(model)
                if model.rows.isEmpty {
                    EmptyStateCard(systemImage: "chart.bar", title: "当前站点还没有服务器",
                                   message: "先去「设备」页添加设备。")
                } else {
                    SectionHeader(title: "每台服务器", trailing: "\(model.rows.count) 台")
                    ForEach(model.rows) { item in
                        NavigationLink { DetailView(server: item.server) } label: {
                            row(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
        }
        .pulsePage()
        .navigationTitle("流量")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refresh() }
    }

    func summary(_ model: Model) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本站累计").font(.title3.bold())
                    Text("合计 \(bytes(model.totalIn + model.totalOut))")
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
        }
        .padding(PulseLayout.cardPadding)
        .heroGlass()
    }

    func row(_ row: Row) -> some View {
        let server = row.server
        let metrics = row.metrics
        // 配额比的是本账期用量（makeModel 预计算），不是开机累计量；
        // 没基线时 total 为 nil，进度条不画、文字如实说数据不足。
        let cycleTotal = row.cycleTotal
        let total = cycleTotal ?? 0
        let quota = server.trafficQuotaGB * 1073741824
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(metrics == nil ? Color.gray
                              : metrics?.online == true ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                Text(server.name).font(.headline).lineLimit(1)
                Spacer()
                Text(bytes(metrics?.trafficTotal)).font(.subheadline.bold()).monospacedDigit()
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
            if row.chartPoints.count >= 2 {
                Chart(row.chartPoints) { point in
                    LineMark(x: .value("时间", point.date),
                             y: .value("下行", point.netIn / 1048576))
                        .foregroundStyle(.green)
                    LineMark(x: .value("时间", point.date),
                             y: .value("上行", point.netOut / 1048576))
                        .foregroundStyle(.blue)
                }
                .frame(height: 90)
                Text("速率 MB/s（绿下行 · 蓝上行）")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }
}
