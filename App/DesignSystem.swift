import SwiftUI

/// Pulse 设计系统：全屏页面、液态玻璃功能层、统一间距与卡片层级。
/// 间距只用 4 的倍数：页边距 16、卡片间距 12、卡内边距 16、行内 8。
enum PulseLayout {
    static let page: CGFloat = 16
    static let cardSpacing: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let cardRadius: CGFloat = 22
    static let insetRadius: CGFloat = 14
}

/// 页面背景：系统底色 + 顶部强调色光晕，玻璃卡片才有东西可透。
struct PulseBackground: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            RadialGradient(colors: [Color.accentColor.opacity(0.22), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Color.accentColor.opacity(0.10), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 360)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// 全屏页面底：光晕背景 + 隐藏 List/Form 自带底色。
    func pulsePage() -> some View {
        scrollContentBackground(.hidden)
            .background(PulseBackground())
    }

    /// 英雄卡（每页最多一块）：真液态玻璃（iOS 26 SDK 编译时），
    /// 低版本回退 ultraThinMaterial + 描边 + 柔和阴影。
    @ViewBuilder
    func heroGlass() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: PulseLayout.cardRadius))
        } else {
            materialCard()
        }
        #else
        materialCard()
        #endif
    }

    func materialCard() -> some View {
        background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: PulseLayout.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .stroke(.white.opacity(0.22), lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
    }

    /// 普通信息卡：平涂次级底 + 细描边，成排出现不逐个上玻璃，滑动不掉帧。
    func plainCard() -> some View {
        background(Color(.secondarySystemGroupedBackground),
                   in: RoundedRectangle(cornerRadius: PulseLayout.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1))
    }

    /// 兼容旧调用：普通卡。
    func glass() -> some View { plainCard() }
}

/// 状态胶囊：在线绿 / 离线红，平涂着色。
struct StatusPill: View {
    let online: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(online ? Color.green : Color.red).frame(width: 7, height: 7)
            Text(online ? "在线" : "离线")
        }
        .font(.caption2.bold())
        .foregroundStyle(online ? Color.green : Color.red)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background((online ? Color.green : Color.red).opacity(0.14), in: Capsule())
    }
}

/// 指标条：标签 + 数值 + 圆角轨道，按阈值变色。
struct MetricBar: View {
    let title: String
    let value: Double?
    var color: Color {
        let v = value ?? 0
        return v > 90 ? .red : v > 70 ? .orange : .accentColor
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(pct(value)).bold().monospacedDigit()
            }
            .font(.caption)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(color)
                        .frame(width: geo.size.width * min(max((value ?? 0) / 100, 0), 1))
                }
            }
            .frame(height: 6)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 分区标题行：标题 + 右侧说明。
struct SectionHeader: View {
    let title: String
    var trailing: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer()
            if let trailing {
                Text(trailing).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }
}

/// NeoServer 式环形仪表：CPU / Memory / Disk。
struct RingGauge: View {
    let title: String
    let value: Double?
    var size: CGFloat = 76
    var color: Color {
        let v = value ?? 0
        return v > 90 ? .red : v > 70 ? .orange : .accentColor
    }
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.08), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: min(max((value ?? 0) / 100, 0), 1))
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(pct(value))
                    .font(size < 52 ? .caption2.bold() : .subheadline.bold())
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: size, height: size)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
