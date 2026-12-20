import Foundation

/// App 与小组件共享的快照，经 App Group 传递。
enum PulseShared {
    static let appGroup = "group.com.example.pulse"
    static let snapshotKey = "pulse.snapshot.v1"
    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }
}

struct WidgetServer: Codable, Identifiable {
    var id: String
    var name: String
    var online: Bool
    var cpu: Double?
    var memory: Double?
    var disk: Double?
    var daysToExpiry: Int?
}

struct PulseSnapshot: Codable {
    var updatedAt = Date()
    var siteName = ""
    var onlineCount = 0
    var totalCount = 0
    var servers: [WidgetServer] = []

    static func load() -> PulseSnapshot? {
        guard let data = PulseShared.defaults?.data(forKey: PulseShared.snapshotKey) else { return nil }
        return try? JSONDecoder().decode(PulseSnapshot.self, from: data)
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) {
            PulseShared.defaults?.set(data, forKey: PulseShared.snapshotKey)
        }
    }
}
