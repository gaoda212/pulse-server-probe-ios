import Foundation
import BackgroundTasks

/// 后台巡检：系统择机唤醒，刷当前站点并触发离线/阈值/到期告警。
enum BackgroundRefresh {
    static let taskID = "com.example.pulse.refresh"

    static func register(store: ServerStore) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            schedule()
            let work = Task { @MainActor in
                if store.backgroundAlerts {
                    await store.refresh(background: true)
                }
                // 过期被取消时也要回报完成，否则系统会记一次未完成任务。
                refreshTask.setTaskCompleted(success: !Task.isCancelled)
            }
            refreshTask.expirationHandler = { work.cancel() }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
