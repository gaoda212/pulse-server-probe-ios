import SwiftUI

@main struct PulseApp: App {
    init() { AppLog.start() }
    @StateObject private var store = ServerStore()
    /// Surge 中控状态：同一份注入 Surge 页与 MCP 页，Tab 切换回来状态不丢。
    @StateObject private var surgeStore = SurgeMCPStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup { ContentView(store: store, surgeStore: surgeStore).environmentObject(store) }
            .onChange(of: scenePhase) { phase in
                switch phase {
                case .active:
                    AppLog.log("前台", "回到前台")
                    store.setForeground(true)
                    Task { await store.refreshIfStale() }
                case .background:
                    AppLog.log("后台", "退到后台")
                    AppLog.markCleanExit()
                    // 后台停 15 秒定时刷新：系统挂起前几秒还在
                    // 发请求耗电，回前台 refreshIfStale 立刻补。
                    store.setForeground(false)
                default:
                    break
                }
            }
    }
}
