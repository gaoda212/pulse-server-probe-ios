import SwiftUI
import UIKit

// MARK: - Nexus 设计系统（去 AI 味重做）
//
// 方向（先定方向再写组件）：真实内容、克制配色、层级靠字号/字重/间距。
// 1. 中性画布 + 白/近白卡片（深色为中性炭灰），弱边框、轻阴影分层；
//    全 App 只用一个主色蓝（主操作/选中），绿=在线、红=危险/离线、
//    橙=警告只作状态反馈，不用多色渐变抢层级。
// 2. 卡片平涂：去掉点阵、辉光、环境光与渐变描边（真机像脏点且费电）；
//    玻璃只留底部药丸（iOS 26 原生，低版本材质回退）。
// 3. 按钮胶囊：主（蓝填充）、次（浅灰填充）、图标（44×44），命中区 ≥44pt。
// 4. 间距 4 的倍数：页边距 16、卡间距 12、卡内边距 16、行内 8。

enum NexusPalette {
    /// 唯一主色：主操作、选中态、链接。克制，不再多色环境光。
    static let accent = Color(red: 0.11, green: 0.38, blue: 0.92)
    /// 旧名别名（图表第二序列用中性灰蓝，与主色拉开但不抢眼）。
    static let indigo = Color(red: 0.42, green: 0.48, blue: 0.60)
    static let cyan = accent
    /// 旧渐变名保留兼容调用方，现为纯主色（无渐变）。
    static let brandGradient: LinearGradient = {
        LinearGradient(colors: [accent, accent],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }()
    /// 页面底：浅色浅灰画布，深色中性近黑。
    static let pageBackground = dynamic(
        dark: UIColor(red: 0.055, green: 0.059, blue: 0.067, alpha: 1),
        light: UIColor(red: 0.949, green: 0.953, blue: 0.961, alpha: 1))
    /// 卡面：浅色纯白，深色抬升一档的中性灰。
    static let card = dynamic(
        dark: UIColor(red: 0.110, green: 0.118, blue: 0.133, alpha: 1),
        light: .white)
    /// 卡内嵌块（统计块/输入框底/次按钮）。
    static let inset = dynamic(
        dark: UIColor(red: 0.157, green: 0.165, blue: 0.180, alpha: 1),
        light: UIColor(red: 0.929, green: 0.937, blue: 0.949, alpha: 1))
    /// 弱边框：只分层，不描彩边。
    static let stroke = dynamic(
        dark: UIColor(red: 1, green: 1, blue: 1, alpha: 0.08),
        light: UIColor(red: 0, green: 0, blue: 0, alpha: 0.06))

    private static func dynamic(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

enum PulseLayout {
    static let page: CGFloat = 16
    static let cardSpacing: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let cardRadius: CGFloat = 18
    static let insetRadius: CGFloat = 12
    static let controlRadius: CGFloat = 24
    static let primaryHeight: CGFloat = 52
    static let secondaryHeight: CGFloat = 48
    static let iconButtonSize: CGFloat = 44
    static let chipHeight: CGFloat = 36
    static let menuRowHeight: CGFloat = 56
}

/// 页面背景：纯中性画布，不加光晕。层级靠卡片与留白。
struct PulseBackground: View {
    var body: some View {
        NexusPalette.pageBackground.ignoresSafeArea()
    }
}

extension View {
    /// 全屏页面底：光晕背景 + 隐藏 List/Form 自带底色。
    func pulsePage() -> some View {
        scrollContentBackground(.hidden)
            .background(PulseBackground())
    }

    /// 头卡与普通卡同一平涂样式（旧名保留）：白卡 + 弱边框 + 轻阴影。
    func heroGlass() -> some View { modifier(NexusCardModifier()) }
    func plainCard() -> some View { modifier(NexusCardModifier()) }
}

// MARK: - 卡面（平涂）
//
// 环境光环境值保留兼容注入点，但不再驱动卡面颜色：
// 所有卡片同一中性样式，选中/状态色只出现在控件本身。

private struct NexusAmbientKey: EnvironmentKey {
    static let defaultValue: Color = NexusPalette.accent
}
extension EnvironmentValues {
    var nexusAmbient: Color {
        get { self[NexusAmbientKey.self] }
        set { self[NexusAmbientKey.self] = newValue }
    }
}

private struct NexusCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(NexusPalette.card,
                        in: RoundedRectangle(cornerRadius: PulseLayout.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .stroke(NexusPalette.stroke, lineWidth: 1))
    }
}

// MARK: - 统一按钮

/// 主按钮：高 52、全宽、主色胶囊。每页至多一个（保存/连接/添加）。
struct PulsePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: PulseLayout.primaryHeight)
            .foregroundStyle(Color.white)
            .background(NexusPalette.accent.opacity(isEnabled ? 1 : 0.35), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(Capsule())
    }
}

/// 次按钮：高 48、浅灰胶囊。成对出现时等宽（调用方 frame）。
struct PulseSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: PulseLayout.secondaryHeight)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .background(NexusPalette.inset, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// 工具栏图标按钮：统一 44×44 命中区、17pt 图标。iOS 26 工具栏
/// 自带玻璃，这里只统一尺寸，不叠加自绘背景。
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

/// 筛选芯片：高 36、命中区补到 44，选中为主色胶囊，未选浅灰。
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
                .background {
                    if selected {
                        Capsule().fill(NexusPalette.accent)
                    } else {
                        Capsule().fill(NexusPalette.inset)
                    }
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 菜单行 / 分区 / 空状态

/// 分区标题：标题 + 右侧等宽说明，层级靠字重与间距，不加装饰条。
struct SectionHeader: View {
    let title: String
    var trailing: String?
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.headline)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 8)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 一级目录菜单行：浅色图标块 + 标题（= 目标页标题）+ 副标题 + 箭头。
/// 放在 plainCard 容器内，行间用 Divider 分隔，不要每行一张卡。
struct MenuRow: View {
    let title: String
    var subtitle: String?
    let systemImage: String
    var tint: Color = NexusPalette.accent
    var trailing: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 9))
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

/// 空状态卡：浅色图标 + 标题 + 说明 + 可选主按钮。
struct EmptyStateCard: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(NexusPalette.accent)
                .frame(width: 64, height: 64)
                .background(NexusPalette.accent.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 18))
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

/// 小统计块：大数值 + 标签，深内嵌底。Equatable，值没变不重绘。
struct StatTile: View, Equatable {
    let title: String
    let value: String
    var body: some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.65)
                .monospacedDigit()
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(NexusPalette.inset,
                    in: RoundedRectangle(cornerRadius: PulseLayout.insetRadius))
    }
}

/// 状态胶囊：在线绿 / 离线红，发光点。
struct StatusPill: View, Equatable {
    let online: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(online ? Color.green : Color.red)
                .frame(width: 7, height: 7)
            Text(online ? "在线" : "离线")
        }
        .font(.caption2.bold())
        .foregroundStyle(online ? Color.green : Color.red)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background((online ? Color.green : Color.red).opacity(0.14), in: Capsule())
    }
}

/// 环形仪表：CPU / Memory / Disk，主色实线，超阈值橙/红。Equatable。
struct RingGauge: View, Equatable {
    let title: String
    let value: Double?
    var size: CGFloat = 76
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(NexusPalette.inset, lineWidth: 8)
                Circle()
                    .trim(from: 0, to: min(max((value ?? 0) / 100, 0), 1))
                    .stroke(gaugeGradient,
                            style: StrokeStyle(lineWidth: 8, lineCap: .round))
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
    private var gaugeGradient: AngularGradient {
        let v = value ?? 0
        if v > 90 { return AngularGradient(colors: [.red, .red], center: .center) }
        if v > 70 { return AngularGradient(colors: [.orange, .orange], center: .center) }
        return AngularGradient(colors: [NexusPalette.accent, NexusPalette.accent],
                               center: .center)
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

// MARK: - 悬浮药丸底栏 + 纯色胶囊滑块
//
// 栏体 iOS 26 原生 glassEffect（非 interactive，不做触摸
// 形变），低版本 ultraThinMaterial 回退；滑块是纯色胶囊，
// 可拖动、松手弹性吸附。无辉光/点阵/折射——那些是旧版
// 滑块看着错位、拖动掉帧的来源，已全部删除。
// iPhone 15 Pro Max 430pt 宽：左右边距 16 → 栏宽 398、
// 高 54，五项每项约 76×44，图标 19pt + 小字 10pt。
// 键盘弹出时由根视图收起。

/// 家庭网络中控 Tab：Surge / R2S / Tailscale / MCP / 设置。
/// 设置单列一页，不再在各页顶部重复出现。
enum PulseTab: String, CaseIterable, Identifiable {
    case surge = "Surge"
    case r2s = "R2S"
    case tailscale = "Tailscale"
    case mcp = "MCP"
    case settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .surge: return "bolt.shield"
        case .r2s: return "server.rack"
        case .tailscale: return "point.3.connected.trianglepath.dotted"
        case .mcp: return "terminal"
        case .settings: return "gearshape"
        }
    }
    /// 单一主色（去多色环境光）。
    var ambientColor: Color { NexusPalette.accent }
    var selectedIcon: String {
        switch self {
        case .surge: return "bolt.shield.fill"
        case .r2s: return "server.rack.fill"
        case .tailscale: return "point.3.connected.trianglepath.dotted"
        case .mcp: return "terminal.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct PulsePillTabBar: View {
    @Binding var selection: PulseTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 滑块定版（2026-12-27 多轮真机反馈后推倒重写）：
    /// 旧版错位/卡顿的来源全删——1.7 项宽的辉光椭圆（视觉
    /// 中心被拉偏、看着像卡在两项之间）、透镜 glassEffect
    /// interactive 触摸形变、图标折射缩放+双层交叉淡化
    /// （拖动每帧重绘 16 个图标/文字）、整栏 animation。
    /// 现在只有一块纯色胶囊滑块：宽=一项、左边缘=
    /// 位置×步距，与第 i 项左边缘严格重合，不做中心换算，
    /// 数学上不可能错位。位置只由 GestureState 驱动，
    /// 手势结束/被系统取消自动复位回选中项。
    private struct DragState: Equatable {
        var position: CGFloat?
        var cancelled = false
    }
    @GestureState private var drag = DragState()
    @State private var haptic = UISelectionFeedbackGenerator()
    private let spacing: CGFloat = 2
    private let itemHeight: CGFloat = 44
    private var tabs: [PulseTab] { PulseTab.allCases }
    private var selectedIndex: Int { tabs.firstIndex(of: selection) ?? 0 }
    private var effectivePosition: CGFloat {
        drag.position ?? CGFloat(selectedIndex)
    }
    private var highlightedIndex: Int { nearestIndex(effectivePosition) }
    private var snapAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.15)
            : .spring(response: 0.32, dampingFraction: 0.86)
    }

    var body: some View {
        GeometryReader { geo in
            let count = CGFloat(tabs.count)
            let innerWidth = max(0, geo.size.width - 10)
            let itemWidth = max(0, (innerWidth - spacing * (count - 1)) / count)
            let step = itemWidth + spacing
            ZStack(alignment: .leading) {
                // 滑块：左边缘对齐，offset 钳在栏内。
                Capsule()
                    .fill(NexusPalette.accent.opacity(0.16))
                    .overlay(Capsule().stroke(
                        NexusPalette.accent.opacity(0.35), lineWidth: 1))
                    .frame(width: itemWidth, height: itemHeight)
                    .offset(x: min(max(effectivePosition * step, 0),
                                   max(innerWidth - itemWidth, 0)))
                    // 动画只挂滑块本身：拖动中直接跟手（无动画），
                    // 松手/取消/点按时弹性落到选中项；页面切换
                    // 不带动画，不拖累 TabView 转场。
                    .animation(drag.position == nil ? snapAnimation : nil,
                               value: effectivePosition)
                HStack(spacing: spacing) {
                    ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                        item(tab, index: index, width: itemWidth)
                    }
                }
            }
            .frame(width: innerWidth, height: itemHeight, alignment: .leading)
            .padding(5)
            .contentShape(Capsule())
            .gesture(dragGesture(step: step, itemWidth: itemWidth))
        }
        .frame(height: itemHeight + 10)
        .modifier(PulsePillGlass())
        .onChange(of: highlightedIndex) { _ in
            if drag.position != nil { haptic.selectionChanged() }
        }
        .onAppear { haptic.prepare() }
    }

    private func item(_ tab: PulseTab, index: Int, width: CGFloat) -> some View {
        let highlighted = highlightedIndex == index
        return VStack(spacing: 2) {
            Image(systemName: highlighted ? tab.selectedIcon : tab.icon)
                .font(.system(size: 19, weight: .semibold))
                .frame(height: 22)
            Text(tab.rawValue)
                .font(.system(size: 10,
                              weight: highlighted ? .semibold : .regular))
                .lineLimit(1)
        }
        .foregroundStyle(highlighted ? NexusPalette.accent : Color.secondary)
        .frame(width: width, height: itemHeight)
        .contentShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(selection == tab
            ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { selection = tab }
    }

    /// 手指 x → 滑块连续位置（x 含 5pt 内边距）；
    /// 两端橡皮筋阻尼，滑块不冲出栏体。
    private func position(forX x: CGFloat, step: CGFloat,
                          itemWidth: CGFloat) -> CGFloat {
        let raw = (x - 5 - itemWidth / 2) / step
        let maxPosition = CGFloat(tabs.count - 1)
        if raw < 0 { return max(raw * 0.35, -0.14) }
        if raw > maxPosition {
            return min(maxPosition + (raw - maxPosition) * 0.35,
                       maxPosition + 0.14)
        }
        return raw
    }

    private func dragGesture(step: CGFloat, itemWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($drag) { value, state, _ in
                if state.cancelled { return }
                // 竖向滑出药丸取消：滑块回选中项，松手不切换。
                if abs(value.translation.height) > 44,
                   abs(value.translation.height)
                       > abs(value.translation.width) * 1.5 {
                    state.cancelled = true
                    state.position = nil
                    return
                }
                state.position = position(forX: value.location.x,
                                          step: step, itemWidth: itemWidth)
            }
            .onEnded { value in
                if abs(value.translation.height) > 44,
                   abs(value.translation.height)
                       > abs(value.translation.width) * 1.5 {
                    return
                }
                // 落点以手指实际位置为准，预测只修正 ±0.5 项。
                // 不用 withAnimation 切 selection：页面瞬时切换，
                // 滑块靠自身 animation 滑动，不卡转场。
                let finger = position(forX: value.location.x,
                                      step: step, itemWidth: itemWidth)
                let predicted = position(forX: value.predictedEndLocation.x,
                                         step: step, itemWidth: itemWidth)
                let target = nearestIndex(
                    finger + min(max(predicted - finger, -0.5), 0.5))
                selection = tabs[target]
            }
    }

    private func nearestIndex(_ pos: CGFloat) -> Int {
        min(max(Int(pos.rounded()), 0), tabs.count - 1)
    }
}

/// 药丸栏体：半透明磨砂透内容色 + 高光描边。
private struct PulsePillGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content
                .glassEffect(.regular
                    .tint(Color.primary.opacity(0.04)), in: .capsule)
                .overlay(highlight)
        } else {
            material(content)
        }
        #else
        material(content)
        #endif
    }

    private func material(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(Color.primary.opacity(0.04))
                }
            }
            .overlay(highlight)
    }

    private var highlight: some View {
        Capsule().stroke(NexusPalette.stroke, lineWidth: 1)
    }
}
