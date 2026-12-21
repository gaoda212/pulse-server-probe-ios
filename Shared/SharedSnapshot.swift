import Foundation

/// App 与小组件共享的快照，经 App Group 传递。
enum PulseShared {
    static let appGroup = "group.com.example.pulse"
    static let snapshotKey = "pulse.snapshot.v1"
    /// 小组件选中的服务器 id 列表（空 = 总览模式）。App 内设置页写入，小组件读取。
    static let widgetSelectionKey = "pulse.widgetSelection.v1"
    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static func loadWidgetSelection() -> [String] {
        defaults?.stringArray(forKey: widgetSelectionKey) ?? []
    }
    static func saveWidgetSelection(_ ids: [String]) {
        defaults?.set(ids, forKey: widgetSelectionKey)
    }
}

struct WidgetServer: Codable, Identifiable, Equatable {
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
    /// 当前站点的服务器（总览模式显示）。
    var servers: [WidgetServer] = []
    /// 全部站点的服务器（小组件按选中 id 从这里挑，跨站点也能选）。
    var allServers: [WidgetServer] = []

    enum CodingKeys: String, CodingKey {
        case updatedAt, siteName, onlineCount, totalCount, servers, allServers
    }
    init(updatedAt: Date = Date(), siteName: String = "", onlineCount: Int = 0,
         totalCount: Int = 0, servers: [WidgetServer] = [], allServers: [WidgetServer] = []) {
        self.updatedAt = updatedAt
        self.siteName = siteName
        self.onlineCount = onlineCount
        self.totalCount = totalCount
        self.servers = servers
        self.allServers = allServers
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        siteName = try c.decodeIfPresent(String.self, forKey: .siteName) ?? ""
        onlineCount = try c.decodeIfPresent(Int.self, forKey: .onlineCount) ?? 0
        totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount) ?? 0
        servers = try c.decodeIfPresent([WidgetServer].self, forKey: .servers) ?? []
        // 旧快照没有 allServers，回退到当前站点列表
        allServers = try c.decodeIfPresent([WidgetServer].self, forKey: .allServers) ?? servers
    }

    /// 选中的服务器（按选择顺序，已删的跳过）；没选返回空。
    func pickedServers(selection: [String]) -> [WidgetServer] {
        let pool = allServers.isEmpty ? servers : allServers
        return selection.compactMap { id in pool.first { $0.id == id } }
    }
    /// 小组件实际显示的列表：选了且还存在就显示选中的，否则保持总览（当前站点）。
    func displayServers(selection: [String]) -> [WidgetServer] {
        let picked = pickedServers(selection: selection)
        return picked.isEmpty ? servers : picked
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
