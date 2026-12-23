import SwiftUI

@main struct PulseApp: App {
    @StateObject private var store: ServerStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 只看数据：不再常驻运维调度（定时命令/延迟任务代码保留但不启动）。
        let store = ServerStore()
        _store = StateObject(wrappedValue: store)
        BackgroundRefresh.register(store: store)
        BackgroundRefresh.schedule()
    }

    var body: some Scene {
        WindowGroup { ContentView().environmentObject(store) }
            .onChange(of: scenePhase) { phase in
                if phase == .background { BackgroundRefresh.schedule() }
                if phase == .active { Task { await store.refreshIfStale() } }
            }
    }
}
