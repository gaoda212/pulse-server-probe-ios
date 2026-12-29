import Foundation

@MainActor final class ServerStore: ObservableObject {
    // didSet 只做落盘，不做 oldValue 全量比对：原 dataVersion
    // 派生缓存（HomeModel）已随总览页删除，比对 metrics 字典
    // （含 Tailscale peer 列表）纯属每轮刷新白扫一遍。
    @Published var servers: [ServerNode] = [] { didSet { save() } }
    @Published var metrics: [UUID: Metrics] = [:]
    @Published var history: [UUID: [HistoryPoint]] = [:]
    /// 不 @Published：每轮刷新改两次，发布就等于每轮多两次
    /// 全树失效；界面靠 metrics 本身更新，不靠这两个字段。
    private(set) var refreshing = false
    private(set) var lastRefreshAt: Date?
    /// 前台刷新间隔固定 15 秒（与历史采样对齐），无设置入口。
    static let refreshInterval: TimeInterval = 15
    private var refreshPending = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var historyLoaded = false
    /// 保存失败提示（Keychain 写不进时不覆盖旧配置，见 save）。
    @Published var saveError: String?
    /// 上次保存时各设备的 token（内存值）。保存时据此同步 Keychain：
    /// 非空写入；由非空变空（用户在编辑页清掉）才删 Keychain。
    /// 启动时若 Keychain 读不到（设备未解锁等）内存 token 为空、这里也为空，
    /// 保存不会误删 Keychain 里真正的 token。
    private var lastSavedServerTokens: [UUID: String] = [:]
    private static let historyQueue = DispatchQueue(label: "pulse.history.save")
    private var timer: Timer?
    init() {
        // 残留清理：站点/告警/后台巡检/小组件/Tailscale API
        // 已整链删除，旧键与旧 Key 一并清掉，不留半套。
        for key in ["sites", "currentSite", "interval", "bgAlerts",
                    "alertConfirmCount", "alertDebouncers", "tailscaleTailnet"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // 小组件/App Group 已删：无 entitlement 时 suite 读不到
        // 旧共享容器，清理代码本身是死代码，已删。旧容器数据
        // 成孤儿，删 App 时由系统清。
        KeychainHelper.delete(key: "tailscaleAPIKey")
        // 旧版备份脱敏要整份 JSON 解析，放后台做，不堵启动首帧。
        // 逐元素容错解码：单个坏元素只丢它，整组失败/丢弃时
        // 先备份原始字节，不被种子/新保存覆盖冲掉。
        if let d = UserDefaults.standard.data(forKey: "servers") {
            if let v = try? JSONDecoder().decode([LossyDecodable<ServerNode>].self, from: d) {
                servers = v.compactMap(\.value)
                if servers.count != v.count {
                    StoredDataBackup.preserve(d, forKey: "servers")
                }
            } else {
                StoredDataBackup.preserve(d, forKey: "servers")
            }
        }
        var seenServerIDs = Set<UUID>()
        servers = servers.filter { seenServerIDs.insert($0.id).inserted }
        // 连接信息写死：R2S 永远在，不用添加不用填。带内置
        // Token 连 Agent（局域网免密在真机上被来源网段判定
        // 挡过 401），编辑页可改、存钥匙串。
        let hasR2S = servers.contains {
            HomeNetwork.isR2S(host: $0.host, url: $0.url, name: $0.name)
        }
        if !hasR2S {
            var r2s = ServerNode(name: "nanopi-r2s")
            r2s.host = HomeNetwork.r2sLANHost
            r2s.kind = .customJSON
            r2s.url = HomeNetwork.r2sMetricsURL
            r2s.token = HomeNetwork.r2sAgentToken
            servers.insert(r2s, at: 0)
        } else if !UserDefaults.standard.bool(forKey: "r2sTokenSeeded") {
            // 老种子设备 token 为空：只补一次内置值。之后用户
            // 在编辑页改掉/清掉都以用户为准，不再回填。
            for i in servers.indices
            where servers[i].token.isEmpty
                && HomeNetwork.isR2S(host: servers[i].host,
                                     url: servers[i].url,
                                     name: servers[i].name) {
                servers[i].token = HomeNetwork.r2sAgentToken
            }
        }
        // init 内赋值不触发 didSet 落盘：内置 token 显式存
        // 钥匙串，否则下次启动读回为空、又被标记挡住不补。
        for server in servers
        where server.token == HomeNetwork.r2sAgentToken {
            KeychainHelper.save(server.token, key: server.tokenKeychainKey)
        }
        UserDefaults.standard.set(true, forKey: "r2sTokenSeeded")
        // 历史整份解码（至多 20000 点）放后台：旧版在 init 主线程
        // 同步解码，启动首帧/看门狗都被堵，是闪退与启动卡的嫌疑。
        // 加载完成前 persistHistory 不落盘，避免新点覆盖旧历史。
        lastSavedServerTokens = Dictionary<UUID, String>(
            uniqueKeysWithValues: servers.map { ($0.id, $0.token) })
        // 旧 JSON 明文 token 已在解码时迁移进 Keychain；逐个回读验证都对得上，
        // 才立刻重写 JSON 清掉明文。验证不过（如设备未解锁 Keychain 读不到）
        // 就保留旧 JSON，下次启动再迁，不冒险丢 token。
        let tokensMigrated = servers.allSatisfy {
            $0.token.isEmpty || KeychainHelper.load(key: $0.tokenKeychainKey) == $0.token
        }
        if tokensMigrated { save() }
        restartTimer()
        loadHistoryInBackground()
    }

    private func loadHistoryInBackground() {
        let liveIDs = Set(servers.map(\.id))
        Task.detached(priority: .utility) {
            StoredDataBackup.scrubExisting(forKey: "servers")
            StoredDataBackup.scrubExisting(forKey: "history")
            var loaded: [UUID: [HistoryPoint]] = [:]
            if let d = UserDefaults.standard.data(forKey: "history") {
                if let v = try? JSONDecoder().decode(
                    [UUID: [LossyDecodable<HistoryPoint>]].self, from: d) {
                    var dropped = false
                    loaded = v.mapValues { points in
                        let kept = points.compactMap(\.value)
                        if kept.count != points.count { dropped = true }
                        return kept
                    }
                    if dropped { StoredDataBackup.preserve(d, forKey: "history") }
                } else {
                    StoredDataBackup.preserve(d, forKey: "history")
                }
            }
            let pruned = HistoryPolicy.pruneGlobal(
                loaded.filter { liveIDs.contains($0.key) }
                    .mapValues { HistoryPolicy.prune($0) })
            await MainActor.run { [weak self] in
                guard let self else { return }
                // 合并加载期间新采的点，按日期去重，不丢不重。
                var merged = pruned
                for (id, points) in self.history {
                    var seen = Set((merged[id] ?? []).map(\.date))
                    var combined = merged[id] ?? []
                    for point in points where seen.insert(point.date).inserted {
                        combined.append(point)
                    }
                    merged[id] = HistoryPolicy.prune(combined)
                }
                self.history = HistoryPolicy.pruneGlobal(merged)
                self.historyLoaded = true
                AppLog.log("启动", "历史数据加载完成（\(merged.values.reduce(0) { $0 + $1.count }) 点）")
                self.persistHistory()
            }
        }
    }

    /// 回到前台时数据已过期就立刻刷，不等下一个定时周期。
    func refreshIfStale() async {
        guard let last = lastRefreshAt else { await refresh(); return }
        if Date().timeIntervalSince(last) >= Self.refreshInterval { await refresh() }
    }

    /// 保存服务器配置。Token 只存 Keychain、JSON 不写明文；
    /// Keychain 写入失败时不覆盖旧 JSON（否则重启后 Token
    /// 丢失且无从恢复），保留旧配置并报错，下次保存再试。
    func save() {
        var nextSaved = lastSavedServerTokens
        for server in servers {
            if !server.token.isEmpty {
                if lastSavedServerTokens[server.id] != server.token,
                   !KeychainHelper.save(server.token, key: server.tokenKeychainKey) {
                    saveError = "Token 没存进钥匙串，配置未保存，解锁手机后再试一次。"
                    return
                }
            } else if let previous = lastSavedServerTokens[server.id],
                      !previous.isEmpty {
                KeychainHelper.delete(key: server.tokenKeychainKey)
            }
            nextSaved[server.id] = server.token
        }
        // 已删服务器的 Token 一并清掉，不在钥匙串留孤儿。
        let liveIDs = Set(servers.map(\.id))
        for (id, token) in lastSavedServerTokens where !liveIDs.contains(id) {
            if !token.isEmpty {
                KeychainHelper.delete(key: "server-\(id.uuidString)")
            }
            nextSaved[id] = nil
        }
        guard let d = try? JSONEncoder().encode(servers) else {
            saveError = "配置编码失败，未保存。"
            return
        }
        UserDefaults.standard.set(d, forKey: "servers")
        lastSavedServerTokens = nextSaved
        if saveError != nil { saveError = nil }
    }
    /// 前后台开关定时器：后台停表省电，回前台重启并由
    /// refreshIfStale 立刻补刷，不等下一个周期。
    func setForeground(_ foreground: Bool) {
        if foreground { restartTimer() }
        else { timer?.invalidate(); timer = nil }
    }

    func restartTimer() {
        timer?.invalidate()
        let interval = Self.refreshInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            AppLog.log("定时器", "15 秒刷新触发")
            Task { await self?.refresh() }
        }
        // 给系统合并唤醒的余地，省电且不影响秒级精度需求。
        timer?.tolerance = interval * 0.1
    }

    /// 整轮结果先收齐再一次性发布：逐台赋值 metrics/history 会让整个
    /// 界面在一轮刷新里重绘 N 次，是滑动卡顿的主因之一。
    /// 刷新中再调用不直接返回：标记待刷、等本轮结束补刷一轮，
    /// 下拉刷新/编辑保存后不会拿到旧数据装作刷完了。
    func refresh() async {
        if refreshing {
            // 等待者挂起等通知：旧版 50ms 自旋轮询在主线程
            // 每秒醒 20 次，刷新越慢滑动越卡。
            refreshPending = true
            await withCheckedContinuation { refreshWaiters.append($0) }
            return
        }
        refreshing = true
        repeat {
            refreshPending = false
            await performRefresh()
        } while refreshPending && !Task.isCancelled
        refreshing = false
        let waiters = refreshWaiters
        refreshWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func performRefresh() async {
        let started = Date()
        let isFirstRefresh = lastRefreshAt == nil
        if isFirstRefresh {
            AppLog.log("R2S刷新", "首次刷新开始（\(servers.count) 台）")
        }
        let targets = servers
        var results: [UUID: Metrics] = [:]
        // 并发封顶 8：设备多时一轮全并发会把连接池和电量一起打满，
        // 滑动窗口逐个补位，总耗时基本不变。
        await withTaskGroup(of: (UUID, Metrics).self) { group in
            var iterator = targets.makeIterator()
            for _ in 0..<min(8, targets.count) {
                if let server = iterator.next() {
                    group.addTask { (server.id, await ProbeClient.fetch(server)) }
                }
            }
            for await (id, metrics) in group {
                results[id] = metrics
                if let server = iterator.next() {
                    group.addTask { (server.id, await ProbeClient.fetch(server)) }
                }
            }
        }
        // 任务被取消时被取消的请求会以「离线」回来：整轮作废，不发布假离线。
        if Task.isCancelled { return }
        var newMetrics = metrics
        var newHistory = history
        var historyChanged = false
        // 当前配置按 id 建表：逐台 first(where:) 线性扫 + 全字段比对
        // 是 O(n²)，设备多时每轮刷新都白扫。
        let currentByID = Dictionary<UUID, ServerNode>(
            servers.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for server in targets {
            guard let result = results[server.id] else { continue }
            // 刷新期间被编辑/删除的服务器丢弃本轮结果，避免旧配置的指标
            // 盖掉新配置、或给已删服务器发告警。
            guard currentByID[server.id] == server else { continue }
            newMetrics[server.id] = result
            // 离线不写零点，避免曲线被拉到 0 误导。
            // 历史最多 15 秒写一个点：高频刷新时不然点数暴涨，
            // 还要频繁把整份历史 JSON 编码落盘，滑动和耗电都受影响。
            if result.online {
                var points = newHistory[server.id] ?? []
                if points.last.map({ Date().timeIntervalSince($0.date) >= 15 }) ?? true {
                    points.append(HistoryPoint(
                        cpu: result.cpu ?? 0, memory: result.memory ?? 0,
                        netIn: result.netIn ?? 0, netOut: result.netOut ?? 0,
                        disk: result.disk ?? 0, latencyMs: result.latencyMs ?? 0,
                        load1: result.load1 ?? 0, swap: result.swap ?? 0))
                    newHistory[server.id] = HistoryPolicy.prune(points)
                    historyChanged = true
                }
            }
        }
        let liveIDs = Set(servers.map(\.id))
        var filteredMetrics = newMetrics.filter { liveIDs.contains($0.key) }
        // 值没变不发布（updatedAt 每轮都变，比对时先对齐旧值）：
        // 每轮无条件赋值会让五 Tab 全部重绘，滑动必卡。
        for (id, value) in filteredMetrics {
            if let old = metrics[id] {
                // 易变字段不参与去重比对：延迟/运行时长每轮必变，
                // 不排除则去重永远不命中、每轮全树重绘。
                var probe = value
                probe.updatedAt = old.updatedAt
                probe.latencyMs = old.latencyMs
                probe.uptime = old.uptime
                if var ts = probe.tailscale, let oldTs = old.tailscale {
                    // 只抹易变字段（延迟/流量/最后在线/活跃），在线与
                    // 直连/中继变化必须发布；整表换旧值会把设备上下线吞掉。
                    func normalized(_ peers: [TailscalePeer]) -> [TailscalePeer] {
                        peers.map { peer in
                            var p = peer
                            p.latencyMs = nil; p.rxBytes = nil; p.txBytes = nil
                            p.lastSeen = nil; p.active = false
                            return p
                        }
                    }
                    ts.peers = normalized(ts.peers)
                    var oldNormalized = oldTs
                    oldNormalized.peers = normalized(oldTs.peers)
                    if var selfPeer = ts.selfPeer {
                        selfPeer.latencyMs = nil; selfPeer.rxBytes = nil
                        selfPeer.txBytes = nil; selfPeer.lastSeen = nil
                        selfPeer.active = false
                        ts.selfPeer = selfPeer
                    }
                    if var oldSelf = oldNormalized.selfPeer {
                        oldSelf.latencyMs = nil; oldSelf.rxBytes = nil
                        oldSelf.txBytes = nil; oldSelf.lastSeen = nil
                        oldSelf.active = false
                        oldNormalized.selfPeer = oldSelf
                    }
                    probe.tailscale = ts
                    var oldProbe = old
                    oldProbe.tailscale = oldNormalized
                    if probe == oldProbe { filteredMetrics[id] = old }
                    continue
                }
                if probe == old { filteredMetrics[id] = old }
            }
        }
        if filteredMetrics != metrics {
            metrics = filteredMetrics
            AppLog.log("R2S刷新", "指标已发布（在线 \(filteredMetrics.values.filter(\.online).count)/\(targets.count)）")
        }
        if historyChanged {
            history = HistoryPolicy.pruneGlobal(
                newHistory.filter { liveIDs.contains($0.key) })
            AppLog.log("历史", "历史已追加发布（共 \(history.values.reduce(0) { $0 + $1.count }) 点）")
        }
        if historyChanged { persistHistory() }
        if isFirstRefresh {
            let onlineCount = filteredMetrics.values.filter(\.online).count
            AppLog.log("R2S刷新",
                       "首次刷新完成：在线 \(onlineCount)/\(targets.count)")
        }
        lastRefreshAt = Date()
        // 日志只记异常轮次：离线/慢/首轮。正常 15 秒一轮
        // 全记会把日志刷满，定位闪退反而找不到关键行。
        let elapsed = Date().timeIntervalSince(started)
        let offline = targets.filter {
            filteredMetrics[$0.id]?.online != true
        }.map(\.name)
        if !offline.isEmpty {
            AppLog.error("R2S刷新",
                         "离线：\(offline.joined(separator: "、"))，耗时 \(String(format: "%.1f", elapsed))s")
        } else if elapsed > 5 {
            AppLog.log("R2S刷新",
                       "慢：耗时 \(String(format: "%.1f", elapsed))s")
        }
    }

    /// 历史落盘统一走串行队列：清空/删台的写入排在刷新快照之后，
    /// 旧快照不会把已清掉的历史又写回来；编码也不堵主线程。
    private func persistHistory() {
        guard historyLoaded else { return }
        let snapshot = history
        AppLog.log("历史", "历史落盘排队（共 \(snapshot.values.reduce(0) { $0 + $1.count }) 点）")
        Self.historyQueue.async {
            if snapshot.isEmpty {
                UserDefaults.standard.removeObject(forKey: "history")
            } else if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: "history")
            }
        }
    }
}
