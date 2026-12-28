import Foundation

/// App 与小组件共享的快照与强调色，经 App Group 传递。
enum PulseShared {
    static let appGroup = "group.com.example.pulse"
    static let snapshotKey = "pulse.snapshot.v1"
    static let accentKey = "pulse.accent.v1"
    /// 缓存 suite 实例，不每次访问都新建 UserDefaults。
    static let defaults: UserDefaults? = UserDefaults(suiteName: appGroup)

    /// 强调色同步给小组件：存填充色 RGB（0–1），小组件独立
    /// 进程读不到 App 内主题，靠这里跟随换色。
    static func saveAccent(red: Double, green: Double, blue: Double) {
        defaults?.set([red, green, blue], forKey: accentKey)
    }
    static func loadAccent() -> (red: Double, green: Double, blue: Double)? {
        guard let values = defaults?.array(forKey: accentKey) as? [Double],
              values.count == 3, values.allSatisfy(\.isFinite) else { return nil }
        return (min(max(values[0], 0), 1), min(max(values[1], 0), 1),
                min(max(values[2], 0), 1))
    }
}

struct WidgetServer: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var online: Bool
    var cpu: Double?
    var memory: Double?
    var disk: Double?
}

struct PulseSnapshot: Codable {
    var updatedAt = Date()
    var onlineCount = 0
    var totalCount = 0
    var servers: [WidgetServer] = []

    enum CodingKeys: String, CodingKey {
        case updatedAt, onlineCount, totalCount, servers
    }
    init(updatedAt: Date = Date(), onlineCount: Int = 0,
         totalCount: Int = 0, servers: [WidgetServer] = []) {
        self.updatedAt = updatedAt
        self.onlineCount = onlineCount
        self.totalCount = totalCount
        self.servers = servers
    }
    init(from decoder: Decoder) throws {
        // 旧快照的 siteName/allServers 键自动忽略；servers 即全部设备。
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        onlineCount = try c.decodeIfPresent(Int.self, forKey: .onlineCount) ?? 0
        totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount) ?? 0
        servers = try c.decodeIfPresent([WidgetServer].self, forKey: .servers) ?? []
    }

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
