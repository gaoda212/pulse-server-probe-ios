import WidgetKit
import SwiftUI

struct PulseEntry: TimelineEntry {
    var date: Date
    var snapshot: PulseSnapshot?
}

struct PulseProvider: TimelineProvider {
    func placeholder(in context: Context) -> PulseEntry {
        PulseEntry(date: Date(), snapshot: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (PulseEntry) -> Void) {
        completion(PulseEntry(date: Date(), snapshot: PulseSnapshot.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PulseEntry>) -> Void) {
        let entry = PulseEntry(date: Date(), snapshot: PulseSnapshot.load())
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date()
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct PulseWidgetView: View {
    @Environment(\.widgetFamily) var family
    var entry: PulseEntry

    var body: some View {
        if let snap = entry.snapshot, snap.totalCount > 0 {
            content(snap)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.green)
                Text("打开 Pulse 刷新").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func content(_ snap: PulseSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.green)
                Text(snap.siteName.isEmpty ? "Pulse" : snap.siteName).font(.caption.bold()).lineLimit(1)
                Spacer()
                Text("\(snap.onlineCount)/\(snap.totalCount)").font(.caption.bold())
            }
            if family == .systemSmall {
                if let first = snap.servers.first { row(first) }
                Text(snap.updatedAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                ForEach(Array(snap.servers.prefix(family == .systemLarge ? 8 : 4))) { s in row(s) }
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
            Text(s.cpu.map { "\(Int($0))%" } ?? "—").font(.caption.monospacedDigit())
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
        .configurationDisplayName("Pulse 服务器")
        .description("在线状态、CPU 与到期提醒")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}

@main struct PulseWidgetBundle: WidgetBundle {
    var body: some Widget { PulseWidget() }
}
