import SwiftUI
@main struct PulseApp: App {
 @StateObject private var store = ServerStore()
 var body: some Scene { WindowGroup { ContentView().environmentObject(store) } }
}
