// 构建时生成 App 图标 PNG。
// 背景：远程仓库里 AppIcon-1024.png 曾被误删（只剩 Contents.json），
// 二进制文件无法经文本通道推送，改为每次构建由脚本确定性生成，
// 保证 IPA 里一定有 Assets.car 图标。深蓝底 + 发光 V 形节点连线。
// 注意：本脚本由宿主机 macosx SDK 的 swift 执行（见 project.yml），
// CoreGraphics/ImageIO 是宿主模块，iOS SDK 下 import 不到。
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
let size = 1024
guard let ctx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
    fputs("icon: cannot create context\n", stderr); exit(1)
}
let s = CGFloat(size)
// 背景：深蓝到靛蓝对角渐变（无透明，App 图标要求不透明）
let colors = [
    CGColor(red: 0.04, green: 0.10, blue: 0.28, alpha: 1),
    CGColor(red: 0.08, green: 0.25, blue: 0.62, alpha: 1),
    CGColor(red: 0.05, green: 0.45, blue: 0.72, alpha: 1),
] as CFArray
if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                         colors: colors, locations: [0, 0.55, 1]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s),
                           end: CGPoint(x: s, y: 0), options: [])
}
// V 形粗线（圆头），青白发光
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: x * s, y: (1 - y) * s)
}
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
for (width, alpha) in [(0.20, 0.18), (0.145, 0.35), (0.105, 1.0)] as [(CGFloat, CGFloat)] {
    ctx.setStrokeColor(CGColor(red: 0.55, green: 0.90, blue: 1.0, alpha: alpha))
    ctx.setLineWidth(width * s)
    ctx.beginPath()
    ctx.move(to: point(0.24, 0.26))
    ctx.addLine(to: point(0.50, 0.74))
    ctx.addLine(to: point(0.76, 0.26))
    ctx.strokePath()
}
// 三个节点圆点：两端 + 底部顶点，白色芯
for (x, y, r) in [(0.24, 0.26, 0.052), (0.76, 0.26, 0.052),
                  (0.50, 0.74, 0.062)] as [(CGFloat, CGFloat, CGFloat)] {
    let c = point(x, y)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: c.x - r * s, y: c.y - r * s,
                               width: 2 * r * s, height: 2 * r * s))
}
guard let image = ctx.makeImage() else {
    fputs("icon: cannot make image\n", stderr); exit(1)
}
let url = URL(fileURLWithPath: outPath)
try? FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
guard let dest = CGImageDestinationCreateWithURL(
    url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fputs("icon: cannot create destination\n", stderr); exit(1)
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else {
    fputs("icon: cannot write png\n", stderr); exit(1)
}
print("icon: wrote \(outPath)")
