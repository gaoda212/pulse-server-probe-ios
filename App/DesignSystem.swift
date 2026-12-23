import SwiftUI

// MARK: - Pulse 设计系统（全 UI 唯一来源）
//
// 规则（所有页面共同遵守，不再各页自创样式）：
// 1. 液态玻璃只用在功能层：总览英雄卡、详情头卡、空状态、浮动主按钮、
//    工具栏按钮。iOS 26 用原生 glassEffect / glass 按钮样式（编译期 +
//    运行期双重隔离），低版本回退系统材质 ultraThinMaterial；不自绘假玻璃。
//    成排出现的列表卡一律平涂 plainCard——逐行玻璃/重阴影是滑动掉帧主因。
// 2. 按钮只有三种：主按钮（高 52、全宽）、次按钮（高 48）、图标按钮
//    （44×44）。圆角统一 16 / 胶囊，命中区不小于 44pt。
// 3. 菜单行只有一种 MenuRow：36pt 图标块 + 标题 + 副标题 + 箭头，高 ≥56。
//    入口标题必须与目标页 navigationTitle 逐字一致。
// 4. 间距只用 4 的倍数：页边距 16、卡间距 12、卡内边距 16、行内 8。

enum PulseLayout {
    static let page: CGFloat = 16
    static let cardSpacing: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let cardRadius: CGFloat = 24
    static let insetRadius: CGFloat = 16
    static let controlRadius: CGFloat = 16
    static let primaryHeight: CGFloat = 52
    static let secondaryHeight: CGFloat = 48
    static let iconButtonSize: CGFloat = 44
    static let chipHeight: CGFloat = 36
    static let menuRowHeight: CGFloat = 56
}

/// 页面背景：系统分组底色 + 一层顶部强调色光晕，给玻璃功能层东西可透。
/// 只用一个渐变且不参与列表滚动重绘（挂在 ScrollView 背景上）。
struct PulseBackground: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            RadialGradient(colors: [Color.accentColor.opacity(0.20), .clear],
                           center: .top, startRadius: 0, endRadius: 460)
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

    /// 玻璃功能层（每页最多一块英雄区 + 浮动按钮）：iOS 26 原生液态玻璃，
    /// 低版本回退 ultraThinMaterial + 细描边。不加阴影，避免离屏渲染。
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

    /// 可交互玻璃（浮动主按钮等）：iOS 26 interactive 玻璃，低版本材质胶囊。
    @ViewBuilder
    func interactiveGlass(cornerRadius: CGFloat = PulseLayout.controlRadius) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
        #else
        background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
        #endif
    }

    func materialCard() -> some View {
        background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: PulseLayout.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    /// 普通信息卡：平涂次级底 + 细描边、无阴影，成排出现滑动不掉帧。
    func plainCard() -> some View {
        background(Color(.secondarySystemGroupedBackground),
                   in: RoundedRectangle(cornerRadius: PulseLayout.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1))
    }

    /// 兼容旧调用：普通卡。
    func glass() -> some View { plainCard() }
}

// MARK: - 统一按钮

/// 主按钮：高 52、全宽、圆角 16。每页至多一个（保存/连接/添加）。
struct PulsePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: PulseLayout.primaryHeight)
            .foregroundStyle(Color.white)
            .background(Color.accentColor.opacity(isEnabled ? 1 : 0.35),
                        in: RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
    }
}

/// 次按钮：高 48、圆角 16、平涂次级底。成对出现时等宽（调用方 frame）。
struct PulseSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: PulseLayout.secondaryHeight)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.controlRadius)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
    }
}

/// 工具栏图标按钮：统一 44×44 命中区、17pt 图标。iOS 26 工具栏自带玻璃，
/// 这里只统一尺寸，不叠加自绘背景。
struct PulseIconButton: View {
    let systemImage: String
    let label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: PulseLayout.iconButtonSize, height: PulseLayout.iconButtonSize)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

/// 筛选芯片：高 36、命中区补到 44，选中为强调色胶囊。
struct PulseChip: View {
    let title: String
    let selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.bold())
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: PulseLayout.chipHeight)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor
                            : Color(.secondarySystemGroupedBackground), in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(selected ? 0 : 0.06), lineWidth: 1))
                .frame(minHeight: PulseLayout.iconButtonSize)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 菜单行 / 分区 / 空状态

/// 一级目录菜单行：图标块 + 标题（= 目标页标题）+ 副标题 + 箭头。
/// 放在 plainCard 容器内，行间用 Divider 分隔，不要每行一张卡。
struct MenuRow: View {
    let title: String
    var subtitle: String?
    let systemImage: String
    var tint: Color = .accentColor
    var trailing: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.primary).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.caption.bold()).foregroundStyle(.tertiary)
        }
        .frame(minHeight: PulseLayout.menuRowHeight)
        .contentShape(Rectangle())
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
        .padding(.top, 8)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 空状态卡：图标 + 标题 + 说明 + 可选主按钮，玻璃功能层。
struct EmptyStateCard: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Color.accentColor)
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(PulseLayout.cardPadding)
        .heroGlass()
    }
}

/// 小统计块：数值 + 标签，统一内嵌圆角。
struct StatTile: View, Equatable {
    let title: String
    let value: String
    var body: some View {
        VStack(spacing: 3) {
            Text(value).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                .monospacedDigit()
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: PulseLayout.insetRadius))
    }
}

/// 状态胶囊：在线绿 / 离线红，平涂着色。
struct StatusPill: View, Equatable {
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
struct MetricBar: View, Equatable {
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

/// NeoServer 式环形仪表：CPU / Memory / Disk。Equatable，值没变不重绘。
struct RingGauge: View, Equatable {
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(pct(value))")
    }
}

/// 详情/信息行：左标签右值，统一最小行高 44。
struct InfoRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .frame(minHeight: 44)
    }
}

// MARK: - 悬浮液态玻璃药丸底栏（同 Orbit 口径）
// 全圆角胶囊悬浮于底部安全区上方；iOS 26 原生 glassEffect interactive，
// 低版本 ultraThinMaterial + 细描边回退；选中项主色胶囊高亮 + 描边，
// matchedGeometry 弹簧滑动跟随。键盘弹出时由根视图收起。

enum PulseTab: String, CaseIterable, Identifiable {
    case servers = "服务器"
    case overview = "总览"
    case alerts = "告警"
    case settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .servers: return "server.rack"
        case .overview: return "gauge.with.dots.needle.67percent"
        case .alerts: return "bell.badge"
        case .settings: return "gearshape"
        }
    }
    var selectedIcon: String {
        switch self {
        case .servers: return "server.rack"
        case .overview: return "gauge.with.dots.needle.67percent"
        case .alerts: return "bell.badge.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct PulsePillTabBar: View {
    @Binding var selection: PulseTab
    let namespace: Namespace.ID

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PulseTab.allCases) { tab in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        selection = tab
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: selection == tab ? tab.selectedIcon : tab.icon)
                            .font(.system(size: 19, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(selection == tab ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background {
                        if selection == tab {
                            Capsule()
                                .fill(Color.accentColor.opacity(0.16))
                                .overlay(Capsule().stroke(Color.accentColor.opacity(0.45),
                                                          lineWidth: 1))
                                .matchedGeometryEffect(id: "pulsePillSelection",
                                                       in: namespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.rawValue)
                .accessibilityAddTraits(selection == tab ? [.isSelected] : [])
            }
        }
        .padding(6)
        .modifier(PulsePillGlass())
    }
}

private struct PulsePillGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            material(content)
        }
        #else
        material(content)
        #endif
    }

    func material(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}
