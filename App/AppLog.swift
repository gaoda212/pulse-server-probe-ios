import Foundation
import UIKit

/// 运行日志：给真机修 bug 用。只记关键事件（启动/切页/刷新
/// 结果/错误/写操作），不记请求内容；写入前统一脱敏
/// （复用 MCP 打码：token/key/password/uuid 等整值遮掉），
/// 凭据不进日志文件。文件封顶 512KB，超了保留后一半。
/// 设置页「运行日志」可查看/导出/清空。
enum AppLog {
    private static let queue = DispatchQueue(label: "nexus.applog")
    private static let maxBytes = 512 * 1024
    private static let sessionKey = "appLog.sessionRunning"

    private static var fileURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Nexus", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("app.log")
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// 启动时调用：上次没正常退到后台就标记异常退出，
    /// 下次闪退后导出日志能直接看出崩在哪一步之后。
    static func start() {
        let defaults = UserDefaults.standard
        let crashed = defaults.bool(forKey: sessionKey)
        defaults.set(true, forKey: sessionKey)
        installExceptionHandler()
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        log("启动", "Nexus \(version)（\(build)）iOS \(UIDevice.current.systemVersion)")
        if crashed {
            log("启动", "⚠️ 上次可能异常退出（闪退/被系统杀），看上一条日志停在哪")
        }
    }

    /// 退到后台视为正常结束：清标记，下次启动不误报闪退。
    static func markCleanExit() {
        UserDefaults.standard.set(false, forKey: sessionKey)
    }

    static func log(_ category: String, _ message: String) {
        let clean = SurgeMCPStore.redactText(message)
            .replacingOccurrences(of: "\n", with: " ")
        let line = "[\(formatter.string(from: Date()))] [\(category)] "
            + String(clean.prefix(500)) + "\n"
        queue.async { append(line) }
    }

    static func error(_ category: String, _ message: String) {
        log(category, "❌ " + message)
    }

    private static func append(_ line: String) {
        let url = fileURL
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
        rotateIfNeeded(url)
    }

    private static func rotateIfNeeded(_ url: URL) {
        guard let size = (try? FileManager.default.attributesOfItem(
            atPath: url.path))?[.size] as? Int, size > maxBytes,
              let data = try? Data(contentsOf: url) else { return }
        // 保留后一半，从换行处切，不留半行。
        var tail = data.suffix(maxBytes / 2)
        if let newline = tail.firstIndex(of: 0x0A) {
            tail = tail[tail.index(after: newline)...]
        }
        try? Data(tail).write(to: url)
    }

    /// 未捕获异常先落日志再崩：异常名+原因+调用栈前几帧。
    private static func installExceptionHandler() {
        NSSetUncaughtExceptionHandler { exception in
            let frames = exception.callStackSymbols.prefix(8)
                .joined(separator: " | ")
            AppLog.appendSync(
                "[异常] \(exception.name.rawValue) "
                + "\(exception.reason ?? "") \(frames)\n")
        }
    }

    /// 崩溃路径同步写：异步队列在进程死前来不及落盘。
    fileprivate static func appendSync(_ line: String) {
        let clean = SurgeMCPStore.redactText(line)
        let stamped = "[\(formatter.string(from: Date()))] " + clean
        queue.sync { append(stamped) }
    }

    static func readAll() -> String {
        queue.sync {
            (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        }
    }

    static func clear() {
        queue.async {
            try? FileManager.default.removeItem(at: fileURL)
        }
        log("日志", "已清空")
    }

    /// 导出文件：带版本头，分享出去能直接定位版本。
    static func exportURL() -> URL {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let header = "Nexus \(version)（\(build)）运行日志\n"
            + "iOS \(UIDevice.current.systemVersion) · "
            + "\(UIDevice.current.model)\n\n"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Nexus-运行日志.txt")
        try? (header + readAll()).write(
            to: url, atomically: true, encoding: .utf8)
        return url
    }
}
