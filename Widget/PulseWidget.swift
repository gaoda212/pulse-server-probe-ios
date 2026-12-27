import WidgetKit
import SwiftUI

struct PulseEntry: TimelineEntry {
    var date: Date
    var snapshot: PulseSnapshot?
    /// App 内选中的服务器 id（空 = 总览）。
    var selection: [String] = []
}

struct PulseProvider: TimelineProvider {
    func placeholder(in context: Context) -> PulseEntry {
        PulseEntry(date: Date(), snapshot: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (PulseEntry) -> Void) {
        completion(PulseEntry(date: Date(), snapshot: PulseSnapshot.load(), selection: PulseShared.loadWidgetSelection()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PulseEntry>) -> Void) {
        let entry = PulseEntry(date: Date(), snapshot: PulseSnapshot.load(), selection: PulseShared.loadWidgetSelection())
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date()
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct PulseWidgetView: View {
    @Environment(\.widgetFamily) var family
    var entry: PulseEntry

    var body: some View {
        // 当前站点为空但选中了别的站点的服务器时也要显示选中的，不能只看 totalCount。
        // shown 只算一次往下传，不在 body/content 里反复重算。
        if let snap = entry.snapshot,
           case let shown = snap.displayServers(selection: entry.selection),
           !shown.isEmpty {
            content(snap, shown: shown)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.green)
                Text("打开 Nexus 刷新").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func content(_ snap: PulseSnapshot, shown: [WidgetServer]) -> some View {
        // 锁屏小组件空间小，单独布局，不能把桌面列表硬塞进去。
        if family == .accessoryCircular {
            let online = shown.filter(\.online).count
            VStack(spacing: 1) {
                Image(systemName: "waveform.path.ecg")
                Text("\(online)/\(shown.count)").font(.caption.bold())
            }
        } else if family == .accessoryRectangular {
            VStack(alignment: .leading, spacing: 2) {
                Text("Nexus \(shown.filter(\.online).count)/\(shown.count) 在线")
                    .font(.caption.bold()).lineLimit(1)
                ForEach(Array(shown.prefix(2))) { s in row(s) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            desktopContent(snap, shown: shown)
        }
    }

    @ViewBuilder func desktopContent(_ snap: PulseSnapshot,
                                     shown: [WidgetServer]) -> some View {
        let picked = snap.pickedServers(selection: entry.selection)
        let online = picked.isEmpty ? snap.onlineCount : picked.filter(\.online).count
        let total = picked.isEmpty ? snap.totalCount : picked.count
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.green)
                Text(picked.isEmpty ? (snap.siteName.isEmpty ? "Nexus" : snap.siteName) : "Nexus 选中")
                    .font(.caption.bold()).lineLimit(1)
                Spacer()
                Text(Date().timeIntervalSince(snap.updatedAt) > 3600
                     ? "数据可能过期" : snap.updatedAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(Date().timeIntervalSince(snap.updatedAt) > 3600
                                     ? Color.orange : Color.secondary)
                Text("\(online)/\(total)").font(.caption.bold())
            }
            if family == .systemSmall {
                if let first = shown.first { row(first) }
                Text(snap.updatedAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                ForEach(Array(shown.prefix(family == .systemLarge ? 8 : 4))) { s in row(s) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func row(_ s: WidgetServer) -> some View {
        HStack(spacing: 6) {
            Circle().fill(s.online ? Color.green : Color.red).frame(width: 8, height: 8)
            Text(s.name).font(.caption).lineLimit(1)
            Spacer()
            if let days = s.daysToExpiry, days <= 7 {
                Text(days < 0 ? "已过期" : "\(days)天").font(.caption2).foregroundStyle(.orange)
            }
            Text(s.cpu.flatMap { $0.isFinite ? "\(Int(min(max($0, 0), 100)))%" : nil }
                 ?? "—").font(.caption.monospacedDigit())
        }
    }
}

struct PulseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PulseWidget", provider: PulseProvider()) { entry in
            if #available(iOS 17.0, *) {
                PulseWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
            } else {
                PulseWidgetView(entry: entry).padding()
            }
        }
        .configurationDisplayName("Nexus 服务器")
        .description("在线状态、CPU 与到期提醒；可在 App 设置里选显示哪几台")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}

@main struct PulseWidgetBundle: WidgetBundle {
    var body: some Widget { PulseWidget() }
}
