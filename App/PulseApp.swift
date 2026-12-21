import SwiftUI

@main struct PulseApp: App {
    @StateObject private var store: ServerStore
    @StateObject private var ops: OpsStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = ServerStore()
        _store = StateObject(wrappedValue: store)
        let ops = OpsStore()
        ops.serverProvider = { [weak store] in store?.servers ?? [] }
        _ops = StateObject(wrappedValue: ops)
        BackgroundRefresh.register(store: store)
        BackgroundRefresh.schedule()
    }

    var body: some Scene {
        WindowGroup { ContentView().environmentObject(store).environmentObject(ops) }
            .onChange(of: scenePhase) { phase in
                if phase == .background { BackgroundRefresh.schedule() }
                if phase == .active { Task { await store.refreshIfStale() } }
            }
    }
}
