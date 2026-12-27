import SwiftUI

// MARK: - AI 管理入口（聊天式下指令）
//
// 流程：输入 → 解析（AI 接口或本地规则）→ 只读动作直接执行，
// 写操作先出确认卡（大白话说明将执行什么）→ 用户确认后执行 →
// 结果回显成系统消息。重启 / 停止 Surge 不支持，解析层已拒绝，
// 这里也不会执行。
//
// 接入要求（整合块负责）：本视图需要两个 EnvironmentObject ——
// 现有 ServerStore（store）和 SurgeMCPStore（surge），
// 根视图注入后 AIControlView() 即可放进 Tab，外层包 NavigationStack
// （和现有各 Tab 一致，本视图不自带导航栈）。

struct AIControlView: View {
    @EnvironmentObject var store: ServerStore
    @EnvironmentObject var surge: SurgeMCPStore

    @State private var messages: [AIChatMessage] = []
    @State private var didLoadHistory = false
    @State private var input = ""
    @State private var isParsing = false
    @State private var isExecuting = false
    @State private var pendingAction: AIAction?
    @State private var showSettings = false
    @State private var showClearConfirm = false
    @State private var hasAPIKey = AIConfig.hasAPIKey
    @State private var modelName = AIConfig.load().normalizedModel
    @FocusState private var inputFocused: Bool

    private let quickCommands = ["查状态", "全部测速", "清 DNS 缓存", "切规则模式"]
    private var isBusy: Bool { isParsing || isExecuting || pendingAction != nil }
    private var canSend: Bool {
        !isBusy && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            messageList
            quickCommandBar
            inputBar
        }
        .background(PulseBackground())
        .navigationTitle("AI")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                PulseIconButton(systemImage: "trash", label: "清空历史") {
                    showClearConfirm = true
                }
                .disabled(messages.isEmpty)
                PulseIconButton(systemImage: "gearshape", label: "AI 接口设置") {
                    showSettings = true
                }
            }
        }
        .fullScreenCover(isPresented: $showSettings, onDismiss: reloadConfigState) {
            AISettingsView()
        }
        .confirmationDialog("清空聊天历史？", isPresented: $showClearConfirm,
                            titleVisibility: .visible) {
            Button("清空历史", role: .destructive) { clearHistory() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删本机保存的聊天记录，不影响任何设备和配置。")
        }
        .task {
            // 历史只在首次出现时解码一次：@State 初始值表达式每次
            // 视图重建都会求值，100 条 JSON 不该跟着重绘反复解。
            if !didLoadHistory {
                didLoadHistory = true
                messages = AIChatHistoryStore.load()
            }
            // 预拉一次 Surge 状态，上下文和切节点定位都要用；
            // 没配置 Surge 就不拉，界面上有提示。
            if surge.isConfigured, surge.groups.isEmpty {
                await surge.refresh()
            }
        }
        .onAppear(perform: reloadConfigState)
    }

    // MARK: 消息列表

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PulseLayout.cardSpacing) {
                    if messages.isEmpty { welcomeCard }
                    if !surge.isConfigured { surgeNotConfiguredCard }
                    ForEach(messages) { message in
                        AIChatBubble(message: message)
                    }
                    if isParsing {
                        loadingRow("正在理解指令…")
                    }
                    if let pendingAction {
                        confirmCard(pendingAction)
                    }
                    if isExecuting {
                        loadingRow("正在执行…")
                    }
                    Color.clear.frame(height: 1).id("aiChatBottom")
                }
                .padding(.horizontal, PulseLayout.page)
                .padding(.vertical, PulseLayout.cardSpacing)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _ in scrollToBottom(proxy) }
            .onChange(of: pendingAction) { _ in scrollToBottom(proxy) }
            .onChange(of: isParsing) { _ in scrollToBottom(proxy) }
            .onAppear { scrollToBottom(proxy, animated: false) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo("aiChatBottom", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("aiChatBottom", anchor: .bottom)
        }
    }

    private var welcomeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(NexusPalette.brandGradient,
                                in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Nexus AI").font(.headline)
                    Text("用一句话管全家网络").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("比如「查状态」「把香港组切到 US01」「全部测速」「切全局模式」。"
                 + "只读指令直接执行，改动类指令会先让你确认。")
                .font(.subheadline).foregroundStyle(.secondary)
            if hasAPIKey {
                Text("已配置 AI 接口（模型 \(modelName)），复杂说法也能听懂。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("还没配置 AI 接口，先用基础指令也可以；"
                     + "填上自己的 AI 接口后，复杂说法也能听懂。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("去配置 AI 接口") { showSettings = true }
                    .buttonStyle(PulseSecondaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(PulseLayout.cardPadding)
        .heroGlass()
    }

    private var surgeNotConfiguredCard: some View {
        Label("Surge 还没配置：涉及 Surge 的指令暂时执行不了，"
              + "先去 Surge 页填地址和 Key。查设备状态不受影响。",
              systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PulseLayout.cardPadding)
            .plainCard()
    }

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(minHeight: PulseLayout.iconButtonSize)
        .accessibilityLabel(text)
    }

    // MARK: 确认卡（写操作必须确认）

    private func confirmCard(_ action: AIAction) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("确认执行", systemImage: "hand.raised.fill")
                .font(.headline)
            Text(action.summary)
                .font(.body)
            Text(confirmDetail(action))
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("取消") { cancelPending() }
                    .buttonStyle(PulseSecondaryButtonStyle())
                Button("确认执行") { confirmPending() }
                    .buttonStyle(PulsePrimaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(PulseLayout.cardPadding)
        .plainCard()
        .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
            .stroke(NexusPalette.cyan.opacity(0.55), lineWidth: 1))
    }

    private func confirmDetail(_ action: AIAction) -> String {
        switch action {
        case .switchPolicy(let group, let policy):
            if group.isEmpty {
                return "将切换到节点「\(policy)」。确认前请核对节点名，"
                    + "执行后 Surge 会按新节点出站。"
            }
            return "策略组「\(group)」的当前节点将换成「\(policy)」，"
                + "之后该组的流量走新节点。"
        case .setMode(let mode):
            return "Surge 出站模式将切到\(AIAction.modeTitle(mode))模式，"
                + "所有设备的流量都会受影响。"
        case .testPolicies(let names):
            if names.isEmpty {
                return "将对全部节点逐个测延迟，节点多时要等一会儿。"
            }
            return "将对上面 \(names.count) 个节点逐个测延迟。"
        case .flushDNS:
            return "将清掉 Surge 的 DNS 缓存，之后域名会重新解析，"
                + "短时间内个别请求可能变慢。"
        default:
            return "确认后立即执行。"
        }
    }

    // MARK: 快捷指令 + 输入栏

    private var quickCommandBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickCommands, id: \.self) { command in
                    PulseChip(title: command, selected: false) {
                        send(command)
                    }
                }
            }
            .padding(.horizontal, PulseLayout.page)
        }
        .disabled(isBusy)
        .opacity(isBusy ? 0.5 : 1)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("说一句指令，比如：切到 US01", text: $input, axis: .vertical)
                .lineLimit(1...4)
                .focused($inputFocused)
                .submitLabel(.send)
                .onSubmit { send(input) }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: PulseLayout.iconButtonSize)
                .background(NexusPalette.inset,
                            in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22)
                    .stroke(NexusPalette.stroke, lineWidth: 1))
                .disabled(isBusy)
            Button {
                send(input)
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: PulseLayout.iconButtonSize,
                           height: PulseLayout.iconButtonSize)
                    .background(NexusPalette.brandGradient
                                    .opacity(canSend ? 1 : 0.35),
                                in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("发送指令")
        }
        .padding(.horizontal, PulseLayout.page)
        .padding(.vertical, 8)
        .background(NexusPalette.pageBackground)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: 发送 / 解析 / 确认

    private func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy else { return }
        input = ""
        appendMessage(role: .user, text: text)
        isParsing = true
        Task { @MainActor in
            do {
                let action: AIAction
                if !AIConfig.hasAPIKey,
                   let local = AIClient.localParse(command: text, groups: surge.groups) {
                    // 没填 Key：本地规则带真实策略组匹配，比纯句式更准。
                    action = local
                } else {
                    action = try await AIClient().parse(command: text,
                                                        context: makeContext())
                }
                isParsing = false
                handle(action)
            } catch {
                isParsing = false
                appendMessage(role: .assistant,
                              text: (error as? LocalizedError)?.errorDescription
                                  ?? error.localizedDescription)
            }
        }
    }

    /// 解析结果分发：unknown 直接说明，只读直接执行，写操作上确认卡。
    @MainActor
    private func handle(_ action: AIAction) {
        switch action {
        case .unknown(let text):
            appendMessage(role: .assistant,
                          text: text.isEmpty ? "这句没听懂，换个说法试试。" : text)
        case .queryStatus, .refreshDevices:
            Task { @MainActor in await execute(action) }
        default:
            if surge.isConfigured, surge.groups.isEmpty {
                // 策略组还没拉到：先刷新一次再定位 / 展开，
                // 免得带着空组名或空名单上确认卡。
                isParsing = true
                Task { @MainActor in
                    await surge.refresh()
                    isParsing = false
                    if let resolved = resolveForConfirmation(action) {
                        pendingAction = resolved
                    }
                }
            } else if let resolved = resolveForConfirmation(action) {
                pendingAction = resolved
            }
            // resolve 失败时已在里面回显原因，不上确认卡。
        }
    }

    private func cancelPending() {
        pendingAction = nil
        appendMessage(role: .system, text: "已取消，没有执行。")
    }

    private func confirmPending() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        Task { @MainActor in await execute(action) }
    }

    /// 上确认卡前把动作补全 / 校验：切节点定位策略组、测速展开全部节点。
    /// 校验不过直接回显原因并返回 nil，绝不带着猜测执行。
    @MainActor
    private func resolveForConfirmation(_ action: AIAction) -> AIAction? {
        switch action {
        case .switchPolicy(let group, let policy):
            return resolveSwitch(group: group, policy: policy)
        case .testPolicies(let names) where names.isEmpty:
            let all = allPolicyNames()
            // 还没拉到节点列表时保留空名单，执行时再展开 / 报错。
            return .testPolicies(names: all)
        case .setMode(let mode):
            guard AIAction.normalizedMode(mode) != nil else {
                appendMessage(role: .assistant,
                              text: "要切的模式没听清，只有规则、全局、直连三种。")
                return nil
            }
            return action
        default:
            return action
        }
    }

    @MainActor
    private func resolveSwitch(group: String, policy: String) -> AIAction? {
        // 还没拉到策略组（没配置 / 没刷新）：原样上卡，执行结果会回显错误。
        guard !surge.groups.isEmpty else {
            return .switchPolicy(group: group, policy: policy)
        }
        if !group.isEmpty {
            // 先精确匹配组名；对不上再模糊匹配（用户说的「香港组」
            // 和真实组名「香港」差一个字这类情况），唯一命中才算。
            let matched = surge.groups.first(where: { $0.name == group })
                ?? uniqueFuzzyGroup(named: group)
            guard let matched else {
                appendMessage(role: .assistant,
                              text: "没找到策略组「\(group)」。"
                                  + "当前策略组：\(groupNamesText())。")
                return nil
            }
            guard matched.options.contains(where: { $0.name == policy }) else {
                let options = matched.options.prefix(12).map(\.name)
                    .joined(separator: "、")
                appendMessage(role: .assistant,
                              text: "策略组「\(matched.name)」里没有节点「\(policy)」。"
                                  + "可选节点：\(options)。"
                                  + "把节点名说全再试一次。")
                return nil
            }
            return .switchPolicy(group: matched.name, policy: policy)
        }
        // 没说组：按节点名定位。先精确匹配，再模糊包含匹配。
        let exactGroups = surge.groups.filter { group in
            group.options.contains(where: { $0.name == policy })
        }
        if exactGroups.count == 1 {
            return .switchPolicy(group: exactGroups[0].name, policy: policy)
        }
        if exactGroups.count > 1 {
            let names = exactGroups.map(\.name).joined(separator: "、")
            appendMessage(role: .assistant,
                          text: "节点「\(policy)」在多个策略组里都有（\(names)），"
                              + "请说清是哪个组，比如「把\(exactGroups[0].name)切到\(policy)」。")
            return nil
        }
        let fuzzy = surge.groups.flatMap { group in
            group.options
                .filter { $0.name.localizedCaseInsensitiveContains(policy)
                    || policy.localizedCaseInsensitiveContains($0.name) }
                .map { (group: group.name, policy: $0.name) }
        }
        if fuzzy.count == 1 {
            return .switchPolicy(group: fuzzy[0].group, policy: fuzzy[0].policy)
        }
        if fuzzy.count > 1 {
            let shown = fuzzy.prefix(8).map { "\($0.group) / \($0.policy)" }
                .joined(separator: "、")
            appendMessage(role: .assistant,
                          text: "和「\(policy)」相近的节点有多个：\(shown)。"
                              + "请把节点名说全再试一次。")
            return nil
        }
        appendMessage(role: .assistant,
                      text: "没找到节点「\(policy)」。"
                          + "当前策略组：\(groupNamesText())，"
                          + "可以在 Surge 页看每个组里有哪些节点。")
        return nil
    }

    /// 组名模糊匹配：真实组名包含用户说的名字、或反过来，
    /// 且只命中一个组时才返回，多个命中不猜。
    @MainActor
    private func uniqueFuzzyGroup(named name: String) -> SurgePolicyGroup? {
        let hits = surge.groups.filter {
            $0.name.localizedCaseInsensitiveContains(name)
                || name.localizedCaseInsensitiveContains($0.name)
        }
        return hits.count == 1 ? hits[0] : nil
    }

    @MainActor
    private func groupNamesText() -> String {
        let names = surge.groups.prefix(12).map(\.name).joined(separator: "、")
        return surge.groups.count > 12
            ? "\(names) 等共 \(surge.groups.count) 组" : names
    }

    /// 全部可测速节点：各组里启用中的非子组选项，去重保序。
    @MainActor
    private func allPolicyNames() -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for group in surge.groups {
            for option in group.options where option.enabled && !option.isGroup {
                if seen.insert(option.name).inserted { names.append(option.name) }
            }
        }
        return names
    }

    // MARK: 执行

    @MainActor
    private func execute(_ action: AIAction) async {
        isExecuting = true
        defer { isExecuting = false }
        switch action {
        case .queryStatus:
            if surge.isConfigured { await surge.refresh() }
            await store.refresh()
            appendMessage(role: .system, text: statusText())
        case .refreshDevices:
            await store.refresh()
            appendMessage(role: .system, text: devicesText())
        case .unknown(let text):
            appendMessage(role: .assistant, text: text)
        case .switchPolicy(let group, let policy):
            guard requireSurgeConfigured() else { return }
            let ok = await surge.selectPolicy(group: group, policy: policy)
            appendMessage(role: .system,
                          text: resultText(ok: ok,
                                           success: "已把策略组「\(group)」切到「\(policy)」。"))
        case .setMode(let mode):
            guard requireSurgeConfigured() else { return }
            guard let outboundMode = SurgeOutboundMode(rawValue: mode) else {
                appendMessage(role: .assistant,
                              text: "要切的模式没听清，只有规则、全局、直连三种。")
                return
            }
            let ok = await surge.setMode(outboundMode)
            appendMessage(role: .system,
                          text: resultText(
                            ok: ok,
                            success: "已切到\(AIAction.modeTitle(mode))模式。"))
        case .testPolicies(let names):
            guard requireSurgeConfigured() else { return }
            let targets = names.isEmpty ? allPolicyNames() : names
            guard !targets.isEmpty else {
                appendMessage(role: .system,
                              text: "还没有可测速的节点列表。"
                                  + "先确认 Surge 已配置并刷新状态，再试一次。")
                return
            }
            let results = await surge.testPolicies(names: targets)
            appendMessage(role: .system,
                          text: testResultText(targets: targets, results: results))
        case .flushDNS:
            guard requireSurgeConfigured() else { return }
            let ok = await surge.flushDNS()
            appendMessage(role: .system,
                          text: resultText(ok: ok,
                                           success: "已清除 Surge 的 DNS 缓存。"))
        }
    }

    @MainActor
    private func requireSurgeConfigured() -> Bool {
        guard surge.isConfigured else {
            appendMessage(role: .system,
                          text: "Surge 还没配置，这条指令没执行。"
                              + "先去 Surge 页填地址和 Key，再回来下指令。")
            return false
        }
        return true
    }

    /// 执行结果回显：以 Store 返回的 Bool 为准，失败时带上 lastError 原因。
    @MainActor
    private func resultText(ok: Bool, success: String) -> String {
        if ok { return success }
        if let error = surge.lastError, !error.isEmpty {
            return "没执行成功：\(error)"
        }
        return "没执行成功，Surge 没给具体原因。可以去 Surge 页看状态后重试。"
    }

    /// 测速结果回显：按延迟从低到高列，测不通的标出来。
    @MainActor
    private func testResultText(targets: [String],
                                results: [SurgePolicyTestResult]) -> String {
        if results.isEmpty {
            if let error = surge.lastError, !error.isEmpty {
                return "测速没成功：\(error)"
            }
            return "测速没拿到结果，可以去 Surge 页看状态后重试。"
        }
        let sorted = results.sorted {
            ($0.latencyMs ?? .greatestFiniteMagnitude)
                < ($1.latencyMs ?? .greatestFiniteMagnitude)
        }
        var lines = ["测速完成（\(results.count) / \(targets.count) 个有结果）："]
        for result in sorted.prefix(15) {
            if result.isReachable, let latency = result.latencyMs {
                lines.append("· \(result.name)：\(Int(latency.rounded())) ms")
            } else if let message = result.message, !message.isEmpty {
                lines.append("· \(result.name)：测不通（\(message)）")
            } else {
                lines.append("· \(result.name)：测不通")
            }
        }
        if sorted.count > 15 {
            lines.append("· 等共 \(sorted.count) 个，完整结果在 Surge 页查看")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: 状态文本 / AI 上下文

    @MainActor
    private func statusText() -> String {
        var lines: [String] = []
        if surge.isConfigured {
            if let status = surge.status {
                var parts: [String] = []
                if let profile = status.profile, !profile.isEmpty {
                    parts.append("配置 \(profile)")
                }
                if let mode = status.outboundMode {
                    parts.append("\(mode.title)模式")
                } else if let mode = status.mode, !mode.isEmpty {
                    parts.append("模式 \(mode)")
                }
                if let version = status.version, !version.isEmpty {
                    parts.append("Surge \(version)")
                }
                if let device = status.deviceName, !device.isEmpty {
                    parts.append(device)
                }
                if let uptime = status.uptimeText {
                    parts.append("已运行 \(uptime)")
                }
                lines.append("Surge：" + (parts.isEmpty ? "已连接" : parts.joined(separator: " · ")))
                if let error = surge.lastError, !error.isEmpty {
                    lines.append("（本次刷新报错：\(error)，上面可能是旧状态）")
                }
            } else if let error = surge.lastError, !error.isEmpty {
                lines.append("Surge 状态没拿到：\(error)")
            } else {
                lines.append("Surge 已配置，但还没拿到状态。")
            }
            for group in surge.groups.prefix(10) {
                let selected = group.selected ?? "未选"
                lines.append("· \(group.name) → \(selected)")
            }
            if surge.groups.count > 10 {
                lines.append("· 等共 \(surge.groups.count) 个策略组")
            }
        } else {
            lines.append("Surge 还没配置，先去 Surge 页填地址和 Key 后就能管它。")
        }
        lines.append(devicesText())
        return lines.joined(separator: "\n")
    }

    @MainActor
    private func devicesText() -> String {
        let servers = store.siteServers
        guard !servers.isEmpty else {
            return "设备：还没添加服务器。"
        }
        var lines = ["设备：在线 \(store.onlineCount) / \(servers.count) 台"]
        for server in servers.prefix(10) {
            if let metrics = store.metrics[server.id] {
                if metrics.online {
                    var parts = ["\(server.name) 在线"]
                    if metrics.cpu != nil { parts.append("CPU \(pct(metrics.cpu))") }
                    if metrics.memory != nil { parts.append("内存 \(pct(metrics.memory))") }
                    if let latency = metrics.latencyMs {
                        parts.append("延迟 \(Int(latency.rounded())) ms")
                    }
                    lines.append("· " + parts.joined(separator: " · "))
                } else {
                    lines.append("· \(server.name) 离线")
                }
            } else {
                lines.append("· \(server.name) 还没数据")
            }
        }
        if servers.count > 10 {
            lines.append("· 等共 \(servers.count) 台")
        }
        if let refreshed = store.lastRefreshAt {
            lines.append("（更新于 \(refreshed.formatted(date: .omitted, time: .shortened))）")
        }
        return lines.joined(separator: "\n")
    }

    /// 发给 AI 的上下文：策略组 / 当前选中 / 设备在线情况。
    /// 只放名称和状态，不放主机地址、Token、Key 等敏感信息。
    @MainActor
    private func makeContext() -> String {
        var lines: [String] = []
        if surge.isConfigured {
            if let status = surge.status {
                var parts: [String] = []
                if let profile = status.profile, !profile.isEmpty {
                    parts.append("配置 \(profile)")
                }
                if let mode = status.outboundMode {
                    parts.append("当前\(mode.title)模式")
                }
                lines.append("Surge：" + (parts.isEmpty ? "已连接" : parts.joined(separator: "，")))
            } else {
                lines.append("Surge：已配置，状态未知")
            }
            if surge.groups.isEmpty {
                lines.append("策略组：还没拉到列表")
            } else {
                lines.append("策略组（共 \(surge.groups.count) 组）：")
                for group in surge.groups.prefix(20) {
                    let options = group.options.prefix(40).map(\.name)
                        .joined(separator: "、")
                    let more = group.options.count > 40
                        ? " 等共 \(group.options.count) 个" : ""
                    lines.append("- \(group.name)（当前选中：\(group.selected ?? "未选")）：\(options)\(more)")
                }
                if surge.groups.count > 20 {
                    lines.append("- 等共 \(surge.groups.count) 组，后面的组未列出")
                }
            }
        } else {
            lines.append("Surge：还没配置，涉及 Surge 的动作暂时执行不了")
        }
        let servers = store.siteServers
        if servers.isEmpty {
            lines.append("设备：还没添加服务器")
        } else {
            lines.append("设备（在线 \(store.onlineCount) / \(servers.count) 台）：")
            for server in servers.prefix(20) {
                let state: String
                if let metrics = store.metrics[server.id] {
                    state = metrics.online ? "在线" : "离线"
                } else {
                    state = "还没数据"
                }
                lines.append("- \(server.name)（\(state)）")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: 历史消息

    private func appendMessage(role: AIChatMessage.Role, text: String) {
        // 单条封顶 4000 字：历史只限条数不限长度时，一条超长粘贴/
        // 异常回复就能把 UserDefaults 和列表渲染拖垮。
        let capped = text.count > AIChatHistoryStore.maxTextLength
            ? String(text.prefix(AIChatHistoryStore.maxTextLength)) + "…"
            : text
        messages.append(AIChatMessage(role: role, text: capped))
        if messages.count > AIChatHistoryStore.limit {
            messages.removeFirst(messages.count - AIChatHistoryStore.limit)
        }
        AIChatHistoryStore.save(messages)
    }

    private func clearHistory() {
        messages = []
        pendingAction = nil
        AIChatHistoryStore.clear()
    }

    private func reloadConfigState() {
        hasAPIKey = AIConfig.hasAPIKey
        modelName = AIConfig.load().normalizedModel
    }
}

// MARK: - 聊天消息模型与本地历史

struct AIChatMessage: Identifiable, Codable, Equatable {
    enum Role: String, Codable {
        /// 用户指令。
        case user
        /// AI / 解析层的回复（含听不懂、拒绝说明）。
        case assistant
        /// 执行结果回显。
        case system
    }

    var id = UUID()
    var role: Role
    var text: String
    var date = Date()
}

/// 历史消息存 UserDefaults，上限 100 条，可清空。
enum AIChatHistoryStore {
    static let limit = 100
    static let maxTextLength = 4000
    private static let defaultsKey = "aiChatHistory"

    static func load() -> [AIChatMessage] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let messages = try? JSONDecoder().decode([AIChatMessage].self, from: data)
        else { return [] }
        // 旧版本存的超长消息读出来也截断，不带进列表渲染。
        return messages.suffix(limit).map { message in
            var message = message
            if message.text.count > maxTextLength {
                message.text = String(message.text.prefix(maxTextLength)) + "…"
            }
            return message
        }
    }

    static func save(_ messages: [AIChatMessage]) {
        let capped = Array(messages.suffix(limit))
        if let data = try? JSONEncoder().encode(capped) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

private struct AIChatBubble: View {
    let message: AIChatMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                bubble(gradient: true, foreground: .white)
            }
        case .assistant:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(NexusPalette.brandGradient, in: Circle())
                bubble(gradient: false, foreground: .primary)
                Spacer(minLength: 40)
            }
        case .system:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(NexusPalette.cyan)
                    .font(.subheadline)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.text)
                        .font(.subheadline)
                        .textSelection(.enabled)
                    timeText
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PulseLayout.cardPadding)
            .plainCard()
        }
    }

    private func bubble(gradient: Bool, foreground: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(message.text)
                .font(.body)
                .foregroundStyle(foreground)
                .textSelection(.enabled)
            Text(message.date.formatted(date: .omitted, time: .shortened))
                .font(.caption2)
                .foregroundStyle(foreground.opacity(0.7))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
            if gradient {
                RoundedRectangle(cornerRadius: 20)
                    .fill(NexusPalette.brandGradient)
            } else {
                RoundedRectangle(cornerRadius: 20)
                    .fill(NexusPalette.card)
                    .overlay(RoundedRectangle(cornerRadius: 20)
                        .stroke(NexusPalette.stroke, lineWidth: 1))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var timeText: some View {
        Text(message.date.formatted(date: .omitted, time: .shortened))
            .font(.caption2).foregroundStyle(.secondary)
    }
}

// MARK: - AI 接口设置（全屏编辑页）

/// 填 endpoint / model / Key。Key 用密码框、存 Keychain、不回显：
/// 已保存时输入框留空表示不改，要换就填新的，要删走删除按钮。
struct AISettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = AIConfig.load().endpoint
    @State private var model = AIConfig.load().model
    @State private var apiKeyInput = ""
    @State private var hasSavedKey = AIConfig.hasAPIKey
    @State private var showDeleteKeyConfirm = false

    private var endpointIsValid: Bool {
        let text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return true } // 空 = 用默认地址
        guard let url = URL(string: text) else { return false }
        return AIClient.isEndpointAllowed(url)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Ziggy 本体在 Muse 里，没法直接装进 App。"
                         + "这里接的是你自己的 AI 服务接口（OpenAI 兼容）："
                         + "你下指令，AI 只负责听懂并给出动作，"
                         + "真正执行前会在本机让你确认。")
                        .font(.subheadline)
                    Text("没填 Key 也能用基础指令：查状态、全部测速、"
                         + "清 DNS 缓存、切模式、切到某个节点，本地直接识别。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section {
                    TextField(AIConfig.defaultEndpoint, text: $endpoint)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(AIConfig.defaultModel, text: $model)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField(hasSavedKey ? "已保存，留空不改" : "粘贴 API Key",
                                text: $apiKeyInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if hasSavedKey {
                        Label("Key 已保存在本机 Keychain，不会回显",
                              systemImage: "lock.fill")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("删除已保存的 Key", role: .destructive) {
                            showDeleteKeyConfirm = true
                        }
                        .frame(minHeight: PulseLayout.iconButtonSize)
                    }
                    if !endpointIsValid {
                        Label("接口地址不对：公网地址要用 https（防 Key 明文外发），http 只允许本机/局域网/tailnet",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("AI 接口")
                } footer: {
                    Text("地址填完整的 chat completions 接口，留空用默认的 OpenAI 地址；"
                         + "模型留空用 \(AIConfig.defaultModel)。"
                         + "Key 只存本机 Keychain。下指令时，指令内容和策略组、"
                         + "设备名称会发到你填的接口地址，不会发送任何 Token 和 Key 以外的凭据。")
                }
            }
            .pulsePage()
            .navigationTitle("AI 接口设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minWidth: PulseLayout.iconButtonSize,
                               minHeight: PulseLayout.iconButtonSize)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("保存") { save() }
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .disabled(!endpointIsValid)
                    .padding(.horizontal, PulseLayout.page)
                    .padding(.vertical, 8)
                    .background(NexusPalette.pageBackground)
            }
            .confirmationDialog("删除已保存的 Key？",
                                isPresented: $showDeleteKeyConfirm,
                                titleVisibility: .visible) {
                Button("删除 Key", role: .destructive) {
                    AIConfig.clearAPIKey()
                    apiKeyInput = ""
                    hasSavedKey = false
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后复杂指令听不懂，基础指令仍可本地识别。")
            }
        }
    }

    private func save() {
        AIConfig(endpoint: endpoint, model: model).save()
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            AIConfig.saveAPIKey(key)
        }
        dismiss()
    }
}
