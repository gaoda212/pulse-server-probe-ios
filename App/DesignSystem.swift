import SwiftUI
import UIKit

// MARK: - Nexus 设计系统（家庭网络中控 · 深色高级感）
//
// 风格定版（配合 V 图标）：深靛蓝底 + 青色高光，控制台式信息密度。
// 1. 调色板唯一来源 NexusPalette：靛蓝 indigo + 青 cyan 渐变是品牌色，
//    深色为默认外观；颜色全部动态色，浅色外观下自动换浅底深字，
//    不会因为强制深色卡面在浅色模式里糊成一片。
// 2. 玻璃只用在功能层：总览大卡、Surge 状态卡、空状态、浮动按钮、
//    药丸底栏。iOS 26 原生 glassEffect（编译期 + 运行期双隔离），
//    低版本回退 ultraThinMaterial + 靛蓝着色 + 高光描边，尽量接近。
//    成排列表卡平涂深卡面 + 渐变细描边，逐行玻璃是滑动掉帧主因。
// 3. 按钮三种：主（52 高、品牌渐变）、次（48 高、深卡面）、
//    图标（44×44）。圆角统一，命中区 ≥44pt。
// 4. 间距 4 的倍数：页边距 16、卡间距 12、卡内边距 16、行内 8。

enum NexusPalette {
    /// 品牌靛蓝（V 图标底色系）。
    static let indigo = Color(red: 0.31, green: 0.27, blue: 0.90)
    /// 品牌青（V 图标高光系）。
    static let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)
    /// 品牌渐变：靛蓝 → 青，主按钮/选中态/仪表共用。
    static let brandGradient: LinearGradient = {
        LinearGradient(colors: [indigo, cyan],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }()
    /// 页面底：深色深靛蓝近黑，浅色带靛蓝 tint 的浅灰。
    static let pageBackground = dynamic(
        dark: UIColor(red: 0.027, green: 0.043, blue: 0.102, alpha: 1),
        light: UIColor(red: 0.937, green: 0.945, blue: 0.980, alpha: 1))
    /// 卡面：深色抬升一档的靛蓝灰，浅色纯白。
    static let card = dynamic(
        dark: UIColor(red: 0.067, green: 0.090, blue: 0.180, alpha: 1),
        light: .white)
    /// 卡内嵌块（统计块/输入框底）。
    static let inset = dynamic(
        dark: UIColor(red: 0.102, green: 0.129, blue: 0.251, alpha: 1),
        light: UIColor(red: 0.918, green: 0.933, blue: 0.976, alpha: 1))
    /// 卡描边基色（配合渐变描边用）。
    static let stroke = dynamic(
        dark: UIColor(red: 1, green: 1, blue: 1, alpha: 0.09),
        light: UIColor(red: 0.31, green: 0.27, blue: 0.90, alpha: 0.14))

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
    static let cardRadius: CGFloat = 24
    static let insetRadius: CGFloat = 16
    static let controlRadius: CGFloat = 16
    static let primaryHeight: CGFloat = 52
    static let secondaryHeight: CGFloat = 48
    static let iconButtonSize: CGFloat = 44
    static let chipHeight: CGFloat = 36
    static let menuRowHeight: CGFloat = 56
}

/// 页面背景：深靛蓝底 + 顶部靛蓝/青双光晕，给玻璃功能层东西可透。
/// 只用静态渐变且挂在 ScrollView 背景上，不参与列表滚动重绘。
struct PulseBackground: View {
    var body: some View {
        ZStack {
            NexusPalette.pageBackground
            RadialGradient(colors: [NexusPalette.indigo.opacity(0.30), .clear],
                           center: .top, startRadius: 0, endRadius: 460)
        }
        .ignoresSafeArea()
        // 不用 drawingGroup：全屏栅格化纹理在 3x 屏约 14MB，
        // 五个 Tab 各一份就是几十 MB；静态渐变直接画同样便宜。
    }
}

extension View {
    /// 全屏页面底：光晕背景 + 隐藏 List/Form 自带底色。
    func pulsePage() -> some View {
        scrollContentBackground(.hidden)
            .background(PulseBackground())
    }

    /// 头卡：点阵玻璃 + 环境光（强档）。静态栅格化背景，
    /// 无 backdrop blur，滚动不卡。
    func heroGlass() -> some View { modifier(NexusCardModifier(intensity: 1)) }

    /// 可交互玻璃（浮动主按钮等）：iOS 26 interactive 玻璃。
    @ViewBuilder
    func interactiveGlass(cornerRadius: CGFloat = PulseLayout.controlRadius) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(NexusPalette.indigo.opacity(0.30)).interactive(),
                        in: .rect(cornerRadius: cornerRadius))
                .overlay(gradientStroke(radius: cornerRadius))
        } else {
            materialFallback(radius: cornerRadius)
        }
        #else
        materialFallback(radius: cornerRadius)
        #endif
    }

    func materialCard() -> some View {
        background {
            ZStack {
                RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                    .fill(NexusPalette.indigo.opacity(0.16))
            }
        }
        .overlay(gradientStroke(radius: PulseLayout.cardRadius))
    }

    private func materialFallback(radius: CGFloat) -> some View {
        background {
            ZStack {
                RoundedRectangle(cornerRadius: radius).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: radius)
                    .fill(NexusPalette.indigo.opacity(0.16))
            }
        }
        .overlay(gradientStroke(radius: radius))
    }

    /// 品牌渐变细描边：左上靛蓝、右下青，低透明度，高级感来源。
    func gradientStroke(radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .stroke(LinearGradient(
                colors: [NexusPalette.indigo.opacity(0.55),
                         NexusPalette.cyan.opacity(0.35),
                         NexusPalette.stroke],
                startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1)
    }

    /// 普通信息卡：点阵玻璃 + 环境光（标准档），所有卡片统一。
    func plainCard() -> some View { modifier(NexusCardModifier(intensity: 0.55)) }

    /// 兼容旧调用：普通卡。
    func glass() -> some View { plainCard() }
}

// MARK: - 点阵玻璃卡面（所有卡片）
//
// 用户定版：药丸的点阵凝胶 + 环境光用在所有卡片上。
// 环境光颜色随当前 Tab 主题色（总览青/Surge 靛蓝/AI 紫粉/
// 设备绿/告警琥珀），经 Environment 注入，卡片自动跟随。
// 性能：背景层 drawingGroup 静态栅格化；点阵单 Path 一次
// 填充 + 线性渐变衰减；辉光径向渐变；无 backdrop blur、
// 无阴影，滚动只搬运已栅格化纹理，不回退卡顿修复。

private struct NexusAmbientKey: EnvironmentKey {
    static let defaultValue: Color = NexusPalette.cyan
}
extension EnvironmentValues {
    var nexusAmbient: Color {
        get { self[NexusAmbientKey.self] }
        set { self[NexusAmbientKey.self] = newValue }
    }
}

private struct NexusCardModifier: ViewModifier {
    @Environment(\.nexusAmbient) private var ambient
    let intensity: Double
    func body(content: Content) -> some View {
        content
            .background { NexusCardSurface(color: ambient, intensity: intensity) }
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .stroke(LinearGradient(
                    colors: [ambient.opacity(0.45 * intensity + 0.10),
                             NexusPalette.stroke],
                    startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1))
    }
}

private struct NexusCardSurface: View {
    let color: Color
    let intensity: Double
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .fill(NexusPalette.card)
            // 环境光辉光：左上光源径向衰减，洒满卡面。
            RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .fill(RadialGradient(
                    colors: [color.opacity(0.16 * intensity),
                             color.opacity(0.05 * intensity), .clear],
                    center: .topLeading, startRadius: 0, endRadius: 340))
            // 点阵凝胶：单 Path 全部圆点，渐变控制衰减。
            NexusCardDots(color: color, intensity: intensity)
                .clipShape(RoundedRectangle(cornerRadius: PulseLayout.cardRadius))
            // 顶部高光：玻璃边缘反光。
            RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
                .stroke(LinearGradient(
                    colors: [Color.white.opacity(0.18 * intensity), .clear],
                    startPoint: .top, endPoint: .center), lineWidth: 1)
        }
        .drawingGroup()
        .allowsHitTesting(false)
    }
}

/// 卡面点阵：间距 10pt、半径 1.15pt，左上最亮向右下渐隐。
/// 真机反馈 16pt 间距 + 低 alpha 像稀疏脏点，故加密提亮；
/// 全部点拼成单个 Path 一次填充，避免逐点绘制开销。
private struct NexusCardDots: View {
    let color: Color
    let intensity: Double
    var body: some View {
        Canvas { context, size in
            // 间距 10pt 为基准；超大卡面（整页高卡）按面积放大间距，
            // 点数封顶约 900，Path 不随卡面无界膨胀。常规卡不变。
            let spacing = max(10, (size.width * size.height / 900).squareRoot())
            let radius: CGFloat = 1.15
            var path = Path()
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2
                while x < size.width {
                    path.addEllipse(in: CGRect(x: x - radius, y: y - radius,
                                               width: radius * 2, height: radius * 2))
                    x += spacing
                }
                y += spacing
            }
            context.fill(path, with: .linearGradient(
                Gradient(colors: [color.opacity(0.52 * intensity),
                                  color.opacity(0.34 * intensity),
                                  color.opacity(0.16 * intensity)]),
                startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: size.height)))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 统一按钮

/// 主按钮：高 52、全宽、品牌渐变。每页至多一个（保存/连接/添加）。
struct PulsePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: PulseLayout.primaryHeight)
            .foregroundStyle(Color.white)
            .background(NexusPalette.brandGradient
                            .opacity(isEnabled ? 1 : 0.35),
                        in: RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
    }
}

/// 次按钮：高 48、深卡面 + 渐变描边。成对出现时等宽（调用方 frame）。
struct PulseSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: PulseLayout.secondaryHeight)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .background(NexusPalette.inset,
                        in: RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.controlRadius)
                .stroke(NexusPalette.stroke, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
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

/// 筛选芯片：高 36、命中区补到 44，选中为品牌渐变胶囊。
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
                        Capsule().fill(NexusPalette.brandGradient)
                    } else {
                        Capsule().fill(NexusPalette.inset)
                    }
                }
                .overlay(Capsule().stroke(
                    selected ? Color.clear : NexusPalette.stroke, lineWidth: 1))
                .frame(minHeight: PulseLayout.iconButtonSize)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 菜单行 / 分区 / 空状态

/// 控制台式分区标题：青色小竖条 + 标题 + 右侧等宽说明。
struct SectionHeader: View {
    let title: String
    var trailing: String?
    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(NexusPalette.brandGradient)
                .frame(width: 4, height: 16)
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

/// 一级目录菜单行：渐变图标块 + 标题（= 目标页标题）+ 副标题 + 箭头。
/// 放在 plainCard 容器内，行间用 Divider 分隔，不要每行一张卡。
struct MenuRow: View {
    let title: String
    var subtitle: String?
    let systemImage: String
    var tint: Color = NexusPalette.cyan
    var trailing: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(LinearGradient(
                    colors: [tint, tint.opacity(0.72)],
                    startPoint: .topLeading, endPoint: .bottomTrailing),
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

/// 空状态卡：渐变图标 + 标题 + 说明 + 可选主按钮，玻璃功能层。
struct EmptyStateCard: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(NexusPalette.brandGradient,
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
        .overlay(RoundedRectangle(cornerRadius: PulseLayout.insetRadius)
            .stroke(NexusPalette.stroke, lineWidth: 1))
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

/// 指标条：标签 + 数值 + 渐变轨道，按阈值变色。
struct MetricBar: View, Equatable {
    let title: String
    let value: Double?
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
                    Capsule().fill(NexusPalette.inset)
                    Capsule().fill(barGradient)
                        .frame(width: geo.size.width * min(max((value ?? 0) / 100, 0), 1))
                }
            }
            .frame(height: 6)
        }
        .frame(maxWidth: .infinity)
    }
    private var barGradient: LinearGradient {
        let v = value ?? 0
        if v > 90 {
            return LinearGradient(colors: [.orange, .red],
                                  startPoint: .leading, endPoint: .trailing)
        }
        if v > 70 {
            return LinearGradient(colors: [.yellow, .orange],
                                  startPoint: .leading, endPoint: .trailing)
        }
        return LinearGradient(colors: [NexusPalette.indigo, NexusPalette.cyan],
                              startPoint: .leading, endPoint: .trailing)
    }
}

/// 环形仪表：CPU / Memory / Disk，品牌渐变描边。Equatable。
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
        if v > 90 {
            return AngularGradient(colors: [.orange, .red], center: .center)
        }
        if v > 70 {
            return AngularGradient(colors: [.yellow, .orange], center: .center)
        }
        return AngularGradient(
            colors: [NexusPalette.indigo, NexusPalette.cyan],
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

// MARK: - 悬浮液态玻璃药丸底栏 + 可拖拽液态透镜指示器
//
// 标准（参考 Twitter/Threads 的 Liquid Glass 药丸）：
// 悬浮胶囊栏半透明磨砂透内容色 + 高光描边；选中指示器是
// 一块可拖拽的液态透镜——拖动时横向拉长、
// 前缘探出后缘拖尾、高度微胀但收在栏内、透镜下的图标被放大
// 折射（非均匀缩放）；松手弹性吸附（低阻尼弹簧带过冲）；
// 两端边缘挤压（橡皮筋 + 透镜压扁）；跨 Tab 轻触感。
// 第二参考（点阵凝胶 + 环境光）：透镜内是细小圆点矩阵，
// 中心亮、向边缘渐隐，带蓝紫辉光，像一块有厚度的发光凝胶；
// 环境光颜色随透镜连续位置在各 Tab 主题色间迁移（拖动途中
// 也平滑变色），辉光收在栏内跟随透镜中心，选中图标/文字
// 同色，导航与背景成为一个光学系统。性能：点阵用单个 Canvas
// 一次绘制（约 60 个点）、辉光用径向渐变，无 blur/shadow 新增，
// 只随拖动重绘，静止零开销。
// iPhone 15 Pro Max 430×932pt 基准：左右边距 24 → 栏宽 382、
// 高 54（栏内 44 + 内边距 5），五项每项约 75×44，图标 19pt + 小字 10pt。
// iOS 26 原生 glassEffect interactive（栏体与透镜都是真玻璃，
// 透镜带品牌 tint），低版本 ultraThinMaterial + 着色 + 高光
// 描边回退，形变逻辑同一套。键盘弹出时由根视图收起。

/// 家庭网络中控五 Tab：总览 / Surge / AI / 设备 / 告警。
/// 设置不再占 Tab，入口在总览右上角。
enum PulseTab: String, CaseIterable, Identifiable {
    case overview = "总览"
    case surge = "Surge"
    case ai = "AI"
    case devices = "设备"
    case alerts = "告警"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .surge: return "bolt.shield"
        case .ai: return "sparkles"
        case .devices: return "server.rack"
        case .alerts: return "bell.badge"
        }
    }
    /// 环境光主题色：药丸与所有卡片共用。
    var ambientColor: Color {
        switch self {
        case .overview: return Color(red: 0.13, green: 0.83, blue: 0.93)
        case .surge: return Color(red: 0.38, green: 0.45, blue: 0.98)
        case .ai: return Color(red: 0.85, green: 0.45, blue: 0.95)
        case .devices: return Color(red: 0.20, green: 0.85, blue: 0.60)
        case .alerts: return Color(red: 0.98, green: 0.65, blue: 0.25)
        }
    }
    var selectedIcon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .surge: return "bolt.shield.fill"
        case .ai: return "sparkles"
        case .devices: return "server.rack"
        case .alerts: return "bell.badge.fill"
        }
    }
}

struct PulsePillTabBar: View {
    @Binding var selection: PulseTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 透镜连续位置（Tab 下标为单位）；nil = 未拖动。
    @State private var dragPosition: CGFloat?
    /// 拖动速度归一化 0–1，驱动透镜拉长/拖尾；停手衰减回 0。
    @State private var stretch: CGFloat = 0
    /// 移动方向 -1 / 0 / 1，驱动前缘探出。
    @State private var dragDirection: CGFloat = 0
    @State private var isPressing = false
    @State private var lastHapticIndex: Int?
    @State private var dragSession = 0
    @State private var lastSample: (position: CGFloat, time: Date)?

    private let spacing: CGFloat = 2
    private let itemHeight: CGFloat = 44
    private var tabs: [PulseTab] { PulseTab.allCases }
    private var selectedIndex: Int { tabs.firstIndex(of: selection) ?? 0 }
    private var effectivePosition: CGFloat {
        dragPosition ?? CGFloat(selectedIndex)
    }

    /// 各 Tab 环境光主题色（RGB）：总览青 → Surge 靛蓝 →
    /// AI 紫粉 → 设备绿 → 告警琥珀。按透镜连续位置插值，
    /// 拖动途中颜色连续迁移，不跳变。
    private static let ambientStops: [(r: Double, g: Double, b: Double)] = [
        (0.13, 0.83, 0.93),   // 总览 · 青
        (0.38, 0.45, 0.98),   // Surge · 靛蓝
        (0.85, 0.45, 0.95),   // AI · 紫粉
        (0.20, 0.85, 0.60),   // 设备 · 绿
        (0.98, 0.65, 0.25),   // 告警 · 琥珀
    ]

    /// 当前环境光颜色：透镜位置在相邻主题色之间线性插值。
    private var ambientColor: Color {
        let stops = Self.ambientStops
        let pos = min(max(effectivePosition, 0), CGFloat(stops.count - 1))
        let lower = Int(pos.rounded(.down))
        let upper = min(lower + 1, stops.count - 1)
        let t = Double(pos - CGFloat(lower))
        let a = stops[lower], b = stops[upper]
        return Color(red: a.r + (b.r - a.r) * t,
                     green: a.g + (b.g - a.g) * t,
                     blue: a.b + (b.b - a.b) * t)
    }
    /// 弹性吸附：低阻尼带过冲，像液体回弹；减动效时平滑收尾。
    private var snapAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.15)
            : .spring(response: 0.42, dampingFraction: 0.72)
    }

    var body: some View {
        GeometryReader { geo in
            let count = CGFloat(tabs.count)
            let itemWidth = (geo.size.width - spacing * (count - 1)) / count
            let step = itemWidth + spacing
            // 图标行是唯一参与布局的层；辉光/透镜放 background，
            // 不参与尺寸计算（旧版辉光高 92pt 撑大 ZStack，
            // 把图标行顶到栏外、标签掉到栏下，真机实测溢出）。
            // background 容器固定栏内尺寸并裁成胶囊，辉光与透镜
            // 再怎么形变都出不了栏体。
            HStack(spacing: spacing) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                    item(tab, index: index, width: itemWidth)
                }
            }
            .frame(width: geo.size.width, height: itemHeight)
            .background(alignment: .leading) {
                ZStack(alignment: .leading) {
                    ambientGlow(itemWidth: itemWidth, step: step,
                                totalWidth: geo.size.width)
                    lens(itemWidth: itemWidth, step: step,
                         totalWidth: geo.size.width)
                }
                .frame(width: geo.size.width, height: itemHeight)
                .clipShape(Capsule())
            }
            .contentShape(Capsule())
            .gesture(dragGesture(step: step, itemWidth: itemWidth))
        }
        .frame(height: itemHeight)
        .padding(5)
        .modifier(PulsePillGlass())
        .shadow(color: NexusPalette.indigo.opacity(0.18), radius: 6, y: 3)
        .animation(snapAnimation, value: selection)
    }

    /// 环境光晕：径向渐变椭圆跟随透镜中心、颜色随位置迁移，
    /// 收在栏内（宽 1.7 项、高 = 栏内高），不再溢出屏幕。
    /// 纯渐变无 blur，拖动重绘廉价。
    private func ambientGlow(itemWidth: CGFloat, step: CGFloat,
                             totalWidth: CGFloat) -> some View {
        let glowWidth = itemWidth * 1.7
        let glowHeight = itemHeight
        let rawCenterX = effectivePosition * step + itemWidth / 2
        let centerX = min(max(rawCenterX, glowWidth / 2),
                          max(totalWidth - glowWidth / 2, glowWidth / 2))
        return Ellipse()
            .fill(RadialGradient(
                colors: [ambientColor.opacity(isPressing ? 0.34 : 0.24),
                         ambientColor.opacity(0.08),
                         .clear],
                center: .center, startRadius: 0,
                endRadius: glowWidth / 2))
            .frame(width: glowWidth, height: glowHeight)
            .offset(x: centerX - glowWidth / 2, y: 0)
            .allowsHitTesting(false)
    }

    // MARK: 液态透镜

    /// 透镜几何：静止 = 一项宽；按下微胀；拖动按速度横向拉长
    /// （最高约 1.36 项宽）且中心向前缘探出；两端橡皮筋区
    /// 压扁（边缘挤压）。高度封顶栏内高，中心钳在栏内，
    /// 透镜永远完整留在栏体里（真机反馈掉到栏外后收紧）。
    private func lens(itemWidth: CGFloat, step: CGFloat,
                      totalWidth: CGFloat) -> some View {
        let pos = effectivePosition
        let maxPosition = CGFloat(tabs.count - 1)
        let overshoot = max(0, -pos) + max(0, pos - maxPosition)
        let squeeze = min(overshoot * 1.6, 0.22)
        let widthFactor = reduceMotion
            ? 1
            : (1 + 0.04 * (isPressing ? 1 : 0) + 0.32 * stretch)
                * (1 - squeeze)
        let heightFactor = reduceMotion
            ? 0.92
            : min(0.92 + 0.05 * (isPressing ? 1 : 0) + 0.03 * stretch
                    + squeeze * 0.4, 1)
        let width = itemWidth * widthFactor
        let height = itemHeight * heightFactor
        // 中心对齐当前项中心，再向前缘方向探出（后缘自然拖尾），
        // 最后钳进栏内，两端不探出栏体。
        let rawCenterX = pos * step + itemWidth / 2
            + dragDirection * stretch * step * 0.10
        let centerX = min(max(rawCenterX, width / 2),
                          max(totalWidth - width / 2, width / 2))
        return Capsule()
            .fill(Color.clear)
            .frame(width: width, height: height)
            .modifier(NexusLensGlass(active: isPressing, tint: ambientColor))
            // 点阵凝胶层：圆点矩阵中心亮、边缘渐隐，
            // 颜色取当前环境光提亮，像透镜里封着发光凝胶。
            .overlay {
                NexusDotMatrix(color: ambientColor)
                    .clipShape(Capsule())
            }
            // ZStack 垂直居中已对齐栏内高，y 不再偏移（旧版重复
            // 偏移把透镜往下推，也是掉出栏外的原因之一）。
            .offset(x: centerX - width / 2, y: 0)
            .allowsHitTesting(false)
    }

    private func item(_ tab: PulseTab, index: Int, width: CGFloat) -> some View {
        // 折射强度：透镜中心正对为 1，半径放宽到 1.25 项，
        // 邻项也被透镜边缘扫到、轻微放大，像隔着液体看。
        let distance = abs(effectivePosition - CGFloat(index))
        let intensity = max(0, 1 - distance / 1.25)
        let focus = intensity * intensity
        // opacity 要 Double，intensity 是 CGFloat，先明确转换避免歧义。
        let crossfade: Double = Double(min(intensity * 1.4, 1))
        let selected = selection == tab
        return VStack(spacing: 2) {
            ZStack {
                Image(systemName: tab.icon)
                    .foregroundStyle(Color.secondary)
                    .opacity(1 - crossfade)
                Image(systemName: tab.selectedIcon)
                    .foregroundStyle(ambientColor)
                    .opacity(crossfade)
            }
            .font(.system(size: 19, weight: .semibold))
            .frame(height: 22)
            // 非均匀放大 = 折射扭曲感：横向拉得比纵向多。
            .scaleEffect(x: reduceMotion ? 1 : 1 + 0.10 * focus,
                         y: reduceMotion ? 1 : 1 + 0.14 * focus)
            ZStack {
                Text(tab.rawValue)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(Color.secondary)
                    .opacity(1 - crossfade)
                Text(tab.rawValue)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ambientColor)
                    .opacity(crossfade)
            }
            .lineLimit(1)
            .scaleEffect(reduceMotion ? 1 : 1 + 0.04 * focus)
        }
        .frame(width: width, height: itemHeight)
        .contentShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            withAnimation(snapAnimation) { selection = tab }
        }
    }

    /// 手指 x → 透镜连续位置；两端橡皮筋阻尼，透镜探出后
    /// 由 squeeze 压扁，不冲出栏体太多。
    private func position(forX x: CGFloat, step: CGFloat,
                          itemWidth: CGFloat) -> CGFloat {
        let raw = (x - itemWidth / 2) / step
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
            .onChanged { value in
                let pos = position(forX: value.location.x,
                                   step: step, itemWidth: itemWidth)
                let now = Date()
                if dragPosition == nil {
                    dragSession += 1
                    isPressing = true
                    lastHapticIndex = nearestIndex(pos)
                    lastSample = (pos, now)
                    UIImpactFeedbackGenerator(style: .light)
                        .impactOccurred(intensity: 0.55)
                    withAnimation(snapAnimation) { dragPosition = pos }
                } else {
                    // 速度采样 → 拉长量；方向 → 前缘探出。
                    if let last = lastSample {
                        let dt = max(now.timeIntervalSince(last.time), 0.001)
                        let velocity = (pos - last.position) / CGFloat(dt)
                        let target = min(abs(velocity) / 7, 1)
                        stretch = stretch * 0.55 + target * 0.45
                        if abs(velocity) > 0.4 {
                            dragDirection = velocity > 0 ? 1 : -1
                        }
                    }
                    lastSample = (pos, now)
                    dragPosition = pos
                    let nearest = nearestIndex(pos)
                    if nearest != lastHapticIndex {
                        lastHapticIndex = nearest
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }
            }
            .onEnded { value in
                let current = dragPosition ?? CGFloat(selectedIndex)
                // 甩动按预测落点吸附，最多越过当前一项多。
                let predicted = position(forX: value.predictedEndLocation.x,
                                         step: step, itemWidth: itemWidth)
                let limited = min(max(predicted, current - 1.25), current + 1.25)
                let target = nearestIndex(limited)
                let changed = tabs[target] != selection
                let session = dragSession
                // 松手：透镜弹性吸附 + 拉长/胀大回弹到静止形态。
                withAnimation(snapAnimation) {
                    dragPosition = CGFloat(target)
                    selection = tabs[target]
                    stretch = 0
                    dragDirection = 0
                    isPressing = false
                }
                if changed {
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if dragSession == session {
                        dragPosition = nil
                        lastHapticIndex = nil
                        lastSample = nil
                    }
                }
            }
    }

    private func nearestIndex(_ pos: CGFloat) -> Int {
        min(max(Int(pos.rounded()), 0), tabs.count - 1)
    }
}

/// 点阵凝胶：细小圆点矩阵，中心最亮、向边缘渐隐，
/// 颜色为当前环境光。单个 Canvas 一次绘制全部点（间距 7pt、
/// 半径 1.1pt，透镜内约 60 个），无 blur、无逐点 View，
/// 只在透镜形变/变色时重绘，静止零开销。
private struct NexusDotMatrix: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 7
            let radius: CGFloat = 1.1
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            // 椭圆归一化距离：1 = 透镜边缘，点在边缘完全渐隐。
            let rx = max(size.width / 2, 1)
            let ry = max(size.height / 2, 1)
            // alpha 分 8 档合并成 8 条 Path 一次填充：拖动时每帧
            // 重绘，逐点 fill 是上百次绘制调用，分桶后只剩 8 次，
            // 肉眼看不出档位差（中心 0.55、边缘衰减到 0 不变）。
            let buckets = 8
            var paths = [Path](repeating: Path(), count: buckets)
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2
                while x < size.width {
                    let dx = (x - center.x) / rx
                    let dy = (y - center.y) / ry
                    let d = sqrt(dx * dx + dy * dy)
                    if d < 1 {
                        let alpha = 0.55 * (1 - d) * (1 - d)
                        let bucket = min(Int(alpha / 0.55 * CGFloat(buckets)),
                                         buckets - 1)
                        paths[bucket].addEllipse(in: CGRect(
                            x: x - radius, y: y - radius,
                            width: radius * 2, height: radius * 2))
                    }
                    x += spacing
                }
                y += spacing
            }
            for (bucket, path) in paths.enumerated() where !path.isEmpty {
                let alpha = 0.55 * (CGFloat(bucket) + 0.5) / CGFloat(buckets)
                context.fill(path, with: .color(color.opacity(alpha)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// 透镜玻璃：iOS 26 真玻璃带环境光 tint + interactive 形变；
/// 低版本材质 + 靛蓝青着色 + 顶部高光描边，尽量接近。
private struct NexusLensGlass: ViewModifier {
    let active: Bool
    /// 环境光 tint：随透镜位置迁移的主题色。
    var tint: Color = NexusPalette.indigo
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content
                .glassEffect(.regular
                    .tint(tint.opacity(active ? 0.42 : 0.30))
                    .interactive(), in: .capsule)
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
                    Capsule().fill(LinearGradient(
                        colors: [tint.opacity(active ? 0.42 : 0.30),
                                 NexusPalette.cyan.opacity(active ? 0.30 : 0.20)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .overlay(highlight)
    }

    /// 顶部高光 + 品牌渐变描边：液体边缘的反光。
    private var highlight: some View {
        Capsule().stroke(LinearGradient(
            colors: [Color.white.opacity(0.65),
                     NexusPalette.cyan.opacity(0.45),
                     NexusPalette.indigo.opacity(0.25)],
            startPoint: .top, endPoint: .bottom), lineWidth: 1)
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
                    .tint(NexusPalette.indigo.opacity(0.22))
                    .interactive(), in: .capsule)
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
                    Capsule().fill(NexusPalette.indigo.opacity(0.18))
                }
            }
            .overlay(highlight)
    }

    private var highlight: some View {
        Capsule().stroke(LinearGradient(
            colors: [Color.white.opacity(0.45),
                     NexusPalette.cyan.opacity(0.30),
                     NexusPalette.indigo.opacity(0.20)],
            startPoint: .top, endPoint: .bottom), lineWidth: 1)
    }
}
