import SwiftUI
import UIKit

// MARK: - Nexus 设计系统（去 AI 味重做）
//
// 方向（先定方向再写组件）：真实内容、克制配色、层级靠字号/字重/间距。
// 1. 中性画布 + 白/近白卡片（深色为中性炭灰），弱边框、轻阴影分层；
//    全 App 只用一个强调色（设置里可换，主操作/选中/图标/图表全跟随），
//    绿=在线、红=危险/离线、橙=警告只作状态反馈，不跟强调色混，
//    不用多色渐变抢层级。
// 2. 卡片平涂：去掉点阵、辉光、环境光与渐变描边（真机像脏点且费电）；
//    底栏用原生 TabView（完全按 Surge Panel Pro）。
// 3. 按钮胶囊：主（强调色填充）、次（浅灰填充）、图标（44×44），命中区 ≥44pt。
// 4. 间距 4 的倍数：页边距 16、卡间距 12、卡内边距 16、行内 8。

enum NexusPalette {
    /// 页面底：浅色浅灰画布，深色中性近黑。
    /// 页面底：系统底（浅白/深黑），同 Surge Panel Pro。
    static let pageBackground = dynamic(
        dark: .black,
        light: .white)
    /// 卡面：半透明灰 rgba(128,128,128,0.14)，深浅模式同值，
    /// 无描边无阴影，16pt 连续圆角（1:1 还原 SPP PanelCard）。
    static let card = Color(red: 128 / 255, green: 128 / 255,
                            blue: 128 / 255, opacity: 0.14)
    /// 卡内嵌块/轨道：半透明灰深一档 0.22。
    static let inset = Color(red: 128 / 255, green: 128 / 255,
                             blue: 128 / 255, opacity: 0.22)
    /// 弱边框：只分层，不描彩边。
    static let stroke = dynamic(
        dark: UIColor(red: 1, green: 1, blue: 1, alpha: 0.08),
        light: UIColor(red: 0, green: 0, blue: 0, alpha: 0.06))

    /// 状态色：系统原色，同 Panel Pro（systemGreen/Orange/Red）。
    static let statusGreen = Color.green
    static let statusOrange = Color.orange
    static let statusRed = Color.red

    static func dynamic(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

// MARK: - 强调色（全局驱动）
//
// 设置里选的强调色经 Environment 注入根视图，五页所有主操作、
// 选中态、原生底栏、图标徽章、图表主序列全跟随，不再写死蓝。
// 每套配三色：accent（文字/图标/线条，浅色深一档、深色亮一档，
// 对卡面对比度浅色 ≥4.8、深色 ≥7.3）、fill（主按钮/芯片填充，
// 白字对比度 ≥4.8，深浅模式同色）、chartSecondary（图表第二
// 序列，带同色相的灰调，与主色协调但不抢眼）。浅底一律用
// accent 透明度叠卡面，深浅模式自动适配。状态色（绿/红/橙）
// 不进这里，永远只作反馈。

enum PulseTheme: String, CaseIterable, Identifiable {
    case nexus = "靛蓝青", emerald = "翡翠绿", ocean = "海洋蓝",
         violet = "紫罗兰", sunset = "落日橙", rose = "樱花粉",
         graphite = "石墨灰"
    var id: String { rawValue }

    /// 文字/图标/线条色：浅色用深档压白卡，深色用亮档压炭灰卡。
    /// 静态缓存：旧版每次访问都新建动态 UIColor，body 每轮
    /// 几十处访问就是几十次分配+trait 解析，滚动掉帧。
    var accent: Color { Self.accents[self] ?? Self.accents[.nexus]! }
    private static let accents: [PulseTheme: Color] = [
        .nexus: dynamic(0x1B5BD8, 0x7FB0FF),
        .emerald: dynamic(0x0B7A55, 0x4ADE9E),
        .ocean: dynamic(0x00709E, 0x4CC3E6),
        .violet: dynamic(0x6D4AC8, 0xB79CFF),
        .sunset: dynamic(0xBC5208, 0xFFAB6B),
        .rose: dynamic(0xBE2A61, 0xFF8FB3),
        .graphite: dynamic(0x3F4756, 0xC3CAD6),
    ]

    /// 填充色：主按钮/选中芯片，配白字。深浅模式同色，
    /// 不随 accent 变亮，白字对比度不掉。
    var fill: Color { Self.fills[self] ?? Self.fills[.nexus]! }
    private static let fills: [PulseTheme: Color] = [
        .nexus: rgb(0x1F63DC), .emerald: rgb(0x0B7A55),
        .ocean: rgb(0x00709E), .violet: rgb(0x6D4AC8),
        .sunset: rgb(0xBC5208), .rose: rgb(0xBE2A61),
        .graphite: rgb(0x454E5E),
    ]

    /// 图表第二序列：同色相灰调，与 accent 一组不打架。
    var chartSecondary: Color {
        Self.chartSecondaries[self] ?? Self.chartSecondaries[.nexus]!
    }
    private static let chartSecondaries: [PulseTheme: Color] = [
        .nexus: dynamic(0x7A8CA8, 0x93A5C0),
        .emerald: dynamic(0x7FA08F, 0x9DB8A9),
        .ocean: dynamic(0x7FA3B0, 0x9DBBC6),
        .violet: dynamic(0x9A8FB8, 0xB3A8CC),
        .sunset: dynamic(0xB08D7A, 0xC4A892),
        .rose: dynamic(0xB08A99, 0xC4A3B1),
        .graphite: dynamic(0x8A93A3, 0xA6AEBD),
    ]

    /// 设置页色点：用填充色，所见即按钮色。
    var swatch: Color { fill }

    private static func rgb(_ hex: Int) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
    private static func dynamic(_ light: Int, _ dark: Int) -> Color {
        func ui(_ hex: Int) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                    green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return NexusPalette.dynamic(dark: ui(dark), light: ui(light))
    }
}

private struct NexusThemeKey: EnvironmentKey {
    static let defaultValue = PulseTheme.nexus
}

extension EnvironmentValues {
    /// 当前强调色，根视图注入；换色整树跟随。
    var nexusTheme: PulseTheme {
        get { self[NexusThemeKey.self] }
        set { self[NexusThemeKey.self] = newValue }
    }
}

/// 设计令牌逐项照抄 Panel Pro lib/ui.ts：
/// pagePadding16 pageSpacing16 cardRadius16 cardPadding14
/// cardSpacing10 valueFont22 unitFont13 captionFont12 titleFont15。
enum PulseLayout {
    static let page: CGFloat = 16
    static let cardSpacing: CGFloat = 16
    static let cardInnerSpacing: CGFloat = 10
    static let cardPadding: CGFloat = 14
    static let cardRadius: CGFloat = 16
    static let insetRadius: CGFloat = 12
    static let valueFont: CGFloat = 22
    static let unitFont: CGFloat = 13
    static let captionFont: CGFloat = 12
    static let titleFont: CGFloat = 15
    static let primaryHeight: CGFloat = 52
    static let secondaryHeight: CGFloat = 48
    static let iconButtonSize: CGFloat = 44
    static let chipHeight: CGFloat = 36
    static let menuRowHeight: CGFloat = 56
    /// 滚动内容底部留白：原生 TabView 底栏由系统安全区
    /// 自动避让，这里只留一档呼吸间距，最后一张卡不贴栏。
    static let tabBarClearance: CGFloat = 24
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

    /// 全部卡片同一平涂样式：白卡 + 弱边框，无阴影（滚动不掉帧）。
    func plainCard() -> some View { modifier(NexusCardModifier()) }
}

// MARK: - 卡面（平涂）：所有卡片同一中性样式，选中/状态色只出现在控件本身。

private struct NexusCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(NexusPalette.card,
                        in: RoundedRectangle(
                            cornerRadius: PulseLayout.cardRadius,
                            style: .continuous))

    }
}

// MARK: - 统一按钮

/// 主按钮：高 52、全宽、主色胶囊。每页至多一个（保存/连接/添加）。
struct PulsePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.nexusTheme) private var theme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: PulseLayout.primaryHeight)
            .foregroundStyle(Color.white)
            .background(theme.fill.opacity(isEnabled ? 1 : 0.35),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// 次按钮：默认高 48、浅灰胶囊。与主按钮并排时传 height 对齐等高。
struct PulseSecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = PulseLayout.secondaryHeight
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .background(NexusPalette.inset,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
    @Environment(\.nexusTheme) private var theme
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
                        Capsule().fill(theme.fill)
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
    var subtitle: String?
    var trailing: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15, weight: .semibold))
                if let subtitle {
                    Text(subtitle).font(.system(size: PulseLayout.captionFont)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: PulseLayout.captionFont))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// 统一图标徽章：38×38 浅色底 + 17pt 图标，五页行首全用它，
/// 不再各页自定尺寸/圆角/透明度。
struct IconBadge: View {
    @Environment(\.nexusTheme) private var theme
    let systemImage: String
    /// nil = 跟随强调色；状态类图标才传固定色（红/灰）。
    var color: Color?
    private var resolved: Color { color ?? theme.accent }
    var body: some View {
        // Panel Pro 行首无徽章底：裸图标。
        Image(systemName: systemImage)
            .font(.system(size: 17))
            .foregroundStyle(resolved)
            .frame(width: 24)
    }
}

/// 统一小徽标：状态/类型胶囊，五页同一字号内边距。
struct BadgePill: View {
    @Environment(\.nexusTheme) private var theme
    let title: String
    /// nil = 跟随强调色；状态类徽标才传固定色（橙/红/灰）。
    var color: Color?
    private var resolved: Color { color ?? theme.accent }
    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(resolved)
            .lineLimit(1)
    }
}

/// 事实行：小标签在上、数值在下。状态卡底部一排事实全用它，
/// 等宽左对齐，不再各页自写 VStack。
struct FactItem: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 空状态卡：Panel Pro「开始使用」卡形态——左对齐标题15
/// semibold + 说明13 secondary + plus.circle.fill 18 蓝 +
/// 动作15 semibold 蓝，无大图标无居中。
struct EmptyStateCard: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: PulseLayout.cardInnerSpacing) {
            Text(title).font(.system(size: PulseLayout.titleFont, weight: .semibold))
            Text(message)
                .font(.system(size: 13)).foregroundStyle(.secondary)
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.blue)
                        Text(actionTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.blue)
                    }
                    .frame(minHeight: PulseLayout.iconButtonSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }
}

/// 状态指示：点 8 + 文字 13 同色无底，同 Panel Pro 品牌头。
struct StatusPill: View, Equatable {
    let online: Bool
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(online ? NexusPalette.statusGreen : NexusPalette.statusRed)
                .frame(width: 8, height: 8)
            Text(online ? "在线" : "离线")
                .font(.system(size: 13))
                .foregroundStyle(online ? NexusPalette.statusGreen : NexusPalette.statusRed)
        }
    }
}

/// 环形仪表：CPU / Memory / Disk，强调色实线，超阈值橙/红。
/// 不做 Equatable：强调色在 Environment 里，换色必须重绘。
struct RingGauge: View {
    @Environment(\.nexusTheme) private var theme
    let title: String
    let value: Double?
    var size: CGFloat = 76
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(NexusPalette.inset, lineWidth: 8)
                Circle()
                    .trim(from: 0, to: value?.isFinite == true ? min(max((value ?? 0) / 100, 0), 1) : 0)
                    .stroke(gaugeColor,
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
    private var gaugeColor: Color {
        let v = value ?? 0
        if v > 90 { return NexusPalette.statusRed }
        if v > 70 { return NexusPalette.statusOrange }
        return theme.accent
    }
}

/// 详情/信息行：左标签右值，统一最小行高 44。
struct InfoRow: View {
    let label: String
    let value: String
    var body: some View {
        // Panel Pro InfoRow：标签13 secondary / 值13 右对齐。
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.system(size: 13)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).font(.system(size: 13))
                .multilineTextAlignment(.trailing)
                .lineLimit(2).minimumScaleFactor(0.7)
        }
        .padding(.vertical, 2)
        .frame(minHeight: 36)
    }
}


// MARK: - 品牌头 / 统计卡 / 排行条（学 Surge Panel Pro 的效果，自写实现）
//
// 精髓：页首不是导航标题复读，而是大号粗体名 + 状态点同行、
// 副标题交代更新时间/地址、右侧版本；指标是两列统计卡网格，
// 图标+小标题在上、22pt 粗体数值+单位、副标题/徽标在下；
// 统一间距字号 token、16pt 连续圆角卡。只学布局与层级，
// 不搬其代码/资源；卡面保留 Nexus 白卡与全局强调色口径，
// 指标图标用系统色区分（内存紫/下载蓝/上传绿/连接橙/DNS 青）。

/// 页首品牌头：大名 + 状态点/文案 + 副标题 + 右侧附注。
struct BrandHeader: View {
    let title: String
    var statusText: String?
    var statusColor: Color = NexusPalette.statusGreen
    var subtitle: String?
    var trailing: String?
    var trailingSubtitle: String?
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 28, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if let statusText {
                        HStack(spacing: 4) {
                            Circle().fill(statusColor)
                                .frame(width: 8, height: 8)
                            Text(statusText)
                                .font(.system(size: 13))
                                .foregroundStyle(statusColor)
                                .lineLimit(1)
                        }
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if trailing != nil || trailingSubtitle != nil {
                VStack(alignment: .trailing, spacing: 2) {
                    if let trailing {
                        Text(trailing)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let trailingSubtitle {
                        Text(trailingSubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// 统计卡：图标+标题 / 大数值+单位 / 副标题+徽标，两列网格用。
struct StatCard: View {
    let icon: String
    let iconColor: Color
    let title: String
    let value: String
    var unit: String?
    var subtitle: String?
    var badge: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if subtitle != nil || badge != nil {
                HStack(spacing: 6) {
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                    if let badge {
                        Text(badge)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(NexusPalette.statusRed)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PulseLayout.cardPadding)
        .padding(.vertical, 12)
        .plainCard()
        .accessibilityElement(children: .combine)
    }
}

/// 排行条：照抄 Panel Pro GradientBar——标签14/值13
/// secondary、条高10 圆角5、轨道 rgba(128,128,128,0.22)、
/// 填充双色渐变（5 组色板按 index 轮换）、ratio 钳 0.02–1。
struct RankingBar: View {
    let label: String
    let valueText: String
    let ratio: Double
    var index: Int = 0
    /// Panel Pro TrafficView BAR_COLORS 原值。
    static let barColors: [(Color, Color)] = [
        (Color(red: 0x5E / 255, green: 0x5C / 255, blue: 0xE6 / 255),
         Color(red: 0x64 / 255, green: 0xD2 / 255, blue: 0xFF / 255)),
        (Color(red: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255),
         Color(red: 0x64 / 255, green: 0xD2 / 255, blue: 0xFF / 255)),
        (Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255),
         Color(red: 0x64 / 255, green: 0xD2 / 255, blue: 0xFF / 255)),
        (Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255),
         Color(red: 0xFF / 255, green: 0xD6 / 255, blue: 0x0A / 255)),
        (Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255),
         Color(red: 0xFF / 255, green: 0x37 / 255, blue: 0x5F / 255)),
    ]
    var body: some View {
        let colors = Self.barColors[abs(index) % Self.barColors.count]
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(label).font(.system(size: 14))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(NexusPalette.inset)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(LinearGradient(
                            colors: [colors.0, colors.1],
                            startPoint: .leading, endPoint: .trailing))
                        // ratio 来自网络数据：NaN 时 min/max 钳不住，
                        // NaN 宽度进布局会崩，先判有限再钳。
                        .frame(width: max(10, geo.size.width
                            * (ratio.isFinite
                               ? min(max(ratio, 0.02), 1) : 0.02)))
                }
            }
            .frame(height: 10)
        }
        .accessibilityElement(children: .combine)
    }
}

/// PanelCard：照抄 Panel Pro PanelCard——VStack leading
/// spacing10 padding14 frame 全宽左对齐 + cardBackground。
struct PanelCard<Content: View>: View {
    var spacing: CGFloat = PulseLayout.cardInnerSpacing
    var padding: CGFloat = PulseLayout.cardPadding
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content() }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainCard()
    }
}

// MARK: - 原生 TabView 底栏（完全按 Surge Panel Pro）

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
