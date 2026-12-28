import SwiftUI

@main struct PulseApp: App {
    @StateObject private var store = ServerStore()
    /// Surge 中控状态：同一份注入 Surge 页与 MCP 页，Tab 切换回来状态不丢。
    @StateObject private var surgeStore = SurgeMCPStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup { ContentView(store: store, surgeStore: surgeStore).environmentObject(store) }
            .onChange(of: scenePhase) { phase in
                if phase == .active { Task { await store.refreshIfStale() } }
            }
    }
}
