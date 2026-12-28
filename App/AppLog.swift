import Foundation
import UIKit

/// 运行日志：给真机修 bug 用。只记关键事件（启动/切页/刷新
/// 结果/错误/写操作），不记请求内容；写入前统一脱敏
/// （复用 MCP 打码：token/key/password/uuid 等整值遮掉），
/// 凭据不进日志文件。文件封顶 512KB，超了保留后一半。
///
/// 2026-12-29 闪退教训（v0.12.45 打开约 3 秒崩、连日志都
/// 看不到）后改造：
/// 1. 同步落盘：旧版 queue.async 异步写，进程崩掉时最后几行
///    还在队列里没落盘，日志停在崩溃前很久、定位不了。
///    日志量本来就小（只记关键事件），同步写成本可忽略。
/// 2. 双份镜像：Application Support 一份 + Documents 一份
///    （「文件」App 里能直接看到/分享，App 打不开也能拿日志）。
/// 3. 异常退出标记：上次没正常退后台，下次启动首页横幅
///    提示并可一键导出，不用进设置找。
enum AppLog {
    private static let lock = NSLock()
    private static let maxBytes = 512 * 1024
    private static let sessionKey = "appLog.sessionRunning"

    /// 上次会话是否异常退出（start 时判定，首页横幅用）。
    private(set) static var crashedLastSession = false

    private static var fileURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Nexus", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("app.log")
    }

    /// Documents 镜像：「文件」App 里可见（Info.plist 已开
    /// UIFileSharingEnabled）。App 闪退打不开时也能导出。
    private static var documentsURL: URL {
        let base = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Nexus运行日志.txt")
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// 启动时调用：上次没正常退到后台就标记异常退出，
    /// 首页横幅提示导出；日志同步落盘，崩在哪一步看最后一行。
    static func start() {
        let defaults = UserDefaults.standard
        crashedLastSession = defaults.bool(forKey: sessionKey)
        defaults.set(true, forKey: sessionKey)
        installExceptionHandler()
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        log("启动", "Nexus \(version)（\(build)）iOS \(UIDevice.current.systemVersion)")
        if crashedLastSession {
            log("启动", "⚠️ 上次可能异常退出（闪退/被系统杀），看上一条日志停在哪")
        }
    }

    /// 退到后台视为正常结束：清标记，下次启动不误报闪退。
    static func markCleanExit() {
        UserDefaults.standard.set(false, forKey: sessionKey)
    }

    /// 同步写：返回时已落盘。崩溃前最后一行面包屑不丢。
    static func log(_ category: String, _ message: String) {
        let clean = SurgeMCPStore.redactText(message)
            .replacingOccurrences(of: "\n", with: " ")
        // DateFormatter 非线程安全：多线程同时写日志时
        // formatter 必须在锁内用，否则并发格式化本身能崩。
        lock.lock()
        let line = "[\(formatter.string(from: Date()))] [\(category)] "
            + String(clean.prefix(500)) + "\n"
        appendLocked(line)
        lock.unlock()
    }

    static func error(_ category: String, _ message: String) {
        log(category, "❌ " + message)
    }

    /// 持锁写双份。调用方负责加锁（异常路径用 tryLock 兜底）。
    private static func appendLocked(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        for url in [fileURL, documentsURL] {
            if let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
            rotateIfNeeded(url)
        }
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
    /// tryLock：异常若发生在持锁写日志的线程上，硬等锁会
    /// 死锁到看门狗杀进程、日志也丢；抢不到就无锁直写一份。
    private static func installExceptionHandler() {
        // NSSetUncaughtExceptionHandler 要 C 函数指针，闭包捕获
        // 上下文过不了编译（0.12.46 run #123 红于此）；传顶层
        // 函数，函数内经 AppLog 静态状态访问日志单例。
        NSSetUncaughtExceptionHandler(appLogUncaughtExceptionHandler)
    }

    /// 异常落盘（顶层 C 函数回调进来）：同步写、tryLock 防死锁。
    static func handleUncaughtException(_ exception: NSException) {
        let frames = exception.callStackSymbols.prefix(8)
            .joined(separator: " | ")
        let line = "[\(formatter.string(from: Date()))] [异常] "
            + "\(exception.name.rawValue) "
            + "\(exception.reason ?? "") \(frames)\n"
        let clean = SurgeMCPStore.redactText(line)
        if lock.try() {
            appendLocked(clean)
            lock.unlock()
        } else if let data = clean.data(using: .utf8),
                  let handle = try? FileHandle(
                    forWritingTo: documentsURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
    }

    static func readAll() -> String {
        lock.lock()
        defer { lock.unlock() }
        return (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    static func clear() {
        lock.lock()
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: documentsURL)
        lock.unlock()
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

/// 顶层函数：不捕获任何上下文，可转 C 函数指针。
/// NSSetUncaughtExceptionHandler 专用，勿改成闭包。
private func appLogUncaughtExceptionHandler(_ exception: NSException) {
    AppLog.handleUncaughtException(exception)
}
