import SwiftUI

// MARK: - Surge 控制页（家庭网络中控）
//
// 入口：SurgeControlView(store: SurgeMCPStore)，由根视图持有 store 并传入
// （本页不自建 store，Tab 切换回来状态不丢）。navigationTitle 为「Surge 控制」，
// 一级入口标题须与此逐字一致。
//
// 对接：SurgeMCPStore / SurgeStatus / SurgePolicyGroup / SurgePolicyOption /
// SurgeRequest / SurgeOutboundMode 见 SurgeModels.swift 与 SurgeMCPClient.swift。
// 连接设置走本页未配置引导卡，store.config.endpoint + store.setEndpoint / store.setKey
// （Key 进钥匙串 "surgeMCPKey"，本页不读明文、不回显）。
//
// 样式遵守 DesignSystem：英雄状态卡 heroGlass、成排列表 plainCard、
// 主/次按钮 PulsePrimary/SecondaryButtonStyle、间距只用 PulseLayout。
// 编辑配置走全屏 cover，不用半屏 sheet。所有改动类操作（切模式、
// 选节点、清 DNS）先确认再执行。

private extension SurgeOutboundMode {
    var explanation: String {
        switch self {
        case .rule: return "按配置里的规则分流，该走代理的走代理、该直连的直连。"
        case .global: return "所有流量都走当前选中的代理节点，规则不再生效。"
        case .direct: return "所有流量都不走代理，直接连接。"
        }
    }

    /// 兼容 status.mode 的各种回显写法（rule / global / proxy /
    /// global-proxy / direct / Rule / Global Proxy …），认不出按规则显示。
    static func fromStatus(_ raw: String?) -> SurgeOutboundMode {
        let value = (raw ?? "").lowercased()
        if value.contains("direct") { return .direct }
        if value.contains("global") || value.contains("proxy") { return .global }
        return .rule
    }
}

private struct PendingPolicySelection {
    let group: String
    let policy: String
}

struct SurgeControlView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var store: SurgeMCPStore

    @State private var editingConfig = false
    @State private var didInitialLoad = false
    @State private var expandedGroups: Set<String> = []
    @State private var testingGroups: Set<String> = []
    @State private var testingAll = false
    @State private var testAllTask: Task<Void, Never>?
    @State private var groupVisibleLimit: [String: Int] = [:]
    @State private var testAllDone = 0
    @State private var testAllTotal = 0
    @State private var testAllCurrentGroup = ""
    @State private var failedOnly = true
    @State private var requestsExpanded = false
    @State private var pendingMode: SurgeOutboundMode?
    @State private var pendingSelection: PendingPolicySelection?
    @State private var confirmingFlushDNS = false
    @State private var lazyInfo: [String: String] = [:]
    @State private var lazyLoading: Set<String> = []
    @State private var groupQuery = ""

    init(store: SurgeMCPStore) {
        self.store = store
    }

    private var currentMode: SurgeOutboundMode {
        SurgeOutboundMode.fromStatus(store.status?.mode)
    }

    var body: some View {
        // 每轮渲染只算一次：visibleGroups 搜索时要扫全部组×选项，
        // testableGroups 要逐组过滤选项，旧版 body 里各算 2–3 遍，
        // 请求列表 3 秒轮询发布时整页跟着白扫。
        let visible = visibleGroups
        let testableCount = testableGroups.count
        return ScrollView {
            LazyVStack(spacing: PulseLayout.cardSpacing) {
                if let error = store.lastError, !error.isEmpty, store.isConfigured {
                    errorBanner(error)
                }
                if store.isConfigured {
                    statusCard
                    modeCard
                    actionsRow(testableCount: testableCount)
                    groupsSection(visible: visible)
                    requestsSection
                    detailsSection
                } else {
                    unconfiguredCard
                }
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            // 底部悬浮药丸占位，避免最后一张卡被药丸盖住。
            .padding(.bottom, 72)
        }
        .pulsePage()
        .navigationTitle("Surge")
        .refreshable { await reloadAll() }
        .task {
            guard !didInitialLoad else { return }
            didInitialLoad = true
            if store.isConfigured { await reloadAll() }
        }
        .fullScreenCover(isPresented: $editingConfig) {
            SurgeMCPConfigEditView(
                endpoint: store.config.endpoint,
                hasSavedKey: store.isConfigured
            ) { endpoint, newKey in
                store.setEndpoint(endpoint)
                if let newKey {
                    // setKey 保存后会自动 refresh；再补拉一次请求列表。
                    store.setKey(newKey)
                    Task { await store.loadRequests(failedOnly: failedOnly) }
                } else {
                    Task { await reloadAll() }
                }
            }
        }
        .confirmationDialog(
            "切换到\(pendingMode?.title ?? "")模式？",
            isPresented: Binding(
                get: { pendingMode != nil },
                set: { if !$0 { pendingMode = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("切换到\(pendingMode?.title ?? "")模式") {
                if let mode = pendingMode {
                    Task { await store.setMode(mode) }
                }
                pendingMode = nil
            }
            Button("取消", role: .cancel) { pendingMode = nil }
        } message: {
            Text(pendingMode?.explanation ?? "")
        }
        .confirmationDialog(
            "切换节点？",
            isPresented: Binding(
                get: { pendingSelection != nil },
                set: { if !$0 { pendingSelection = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("切换") {
                if let pending = pendingSelection {
                    Task {
                        await store.selectPolicy(group: pending.group,
                                                 policy: pending.policy)
                    }
                }
                pendingSelection = nil
            }
            Button("取消", role: .cancel) { pendingSelection = nil }
        } message: {
            Text("「\(pendingSelection?.group ?? "")」将改走「\(pendingSelection?.policy ?? "")」，"
                 + "已建立的连接不会立刻断开，新连接走新节点。")
        }
        .confirmationDialog(
            "清除 DNS 缓存？",
            isPresented: $confirmingFlushDNS,
            titleVisibility: .visible
        ) {
            Button("清除") {
                Task { await store.flushDNS() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清掉 Surge 记住的域名解析结果，下次访问会重新解析。"
                 + "改了 DNS 或节点后域名还指向旧地址时用。")
        }
    }

    private func reloadAll() async {
        await store.refresh()
        if store.isConfigured {
            await store.loadRequests(failedOnly: failedOnly)
        }
    }

    // MARK: 错误横幅（大白话 + 重试；未配置时只显示引导卡，不叠横幅）

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 17, weight: .semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text("连不上 Surge").font(.subheadline.bold())
                Text(message).font(.caption).foregroundStyle(.secondary)
                Text("先确认 Surge 正在运行、手机和它在同一个网络里。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("重试") { Task { await reloadAll() } }
                .font(.subheadline.bold())
                .frame(minWidth: PulseLayout.iconButtonSize,
                       minHeight: PulseLayout.iconButtonSize)
                .disabled(store.isLoading)
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: PulseLayout.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: PulseLayout.cardRadius)
            .stroke(Color.orange.opacity(0.35), lineWidth: 1))
    }

    // MARK: 未配置引导

    private var unconfiguredCard: some View {
        EmptyStateCard(
            systemImage: "antenna.radiowaves.left.and.right",
            title: "还没连接 Surge",
            message: "填上 Surge 的 MCP 地址和 Key，就能在这里看状态、"
                + "切模式、换节点。Key 只存在手机钥匙串里，不会显示出来。",
            actionTitle: "填写连接信息"
        ) { editingConfig = true }
    }

    // MARK: 顶部状态卡（本页唯一玻璃功能层）

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("Surge · MCP")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Text(store.status == nil ? "未连接" : "已连接")
                    .font(.caption.bold())
                    .foregroundStyle(store.status == nil ? Color.red : Color.green)
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle).font(.title3.bold()).lineLimit(1)
                    Text(statusSubtitle)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if store.isLoading {
                    ProgressView()
                        .frame(width: PulseLayout.iconButtonSize,
                               height: PulseLayout.iconButtonSize)
                        .accessibilityLabel("正在刷新")
                } else {
                    StatusPill(online: store.status != nil).equatable()
                }
            }
            Divider()
            HStack(spacing: 16) {
                statusFact("模式", currentMode.title)
                statusFact("配置", display(store.status?.profile))
                statusFact("版本", display(store.status?.version))
                statusFact("已运行", store.status?.uptimeText ?? "—")
            }
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .heroGlass()
    }

    private var statusTitle: String {
        if let name = store.status?.deviceName, !name.isEmpty { return name }
        return "Surge"
    }

    private var statusSubtitle: String {
        guard let status = store.status else {
            return store.isLoading ? "正在连接…" : "还没有拿到状态，下拉刷新试试"
        }
        var parts: [String] = []
        if let profile = status.profile, !profile.isEmpty {
            parts.append("配置 \(profile)")
        }
        if let version = status.version, !version.isEmpty {
            parts.append("Surge \(version)")
        }
        if let updated = store.lastUpdatedAt {
            parts.append("更新于 \(updated.formatted(date: .omitted, time: .shortened))")
        }
        return parts.isEmpty ? "已连接" : parts.joined(separator: " · ")
    }

    private func display(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "—" }
        return value
    }

    private func statusFact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold()).lineLimit(1)
                .minimumScaleFactor(0.7).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 全部测速（一级按钮，逐组测，不用逐组展开点）

    private var testableGroups: [SurgePolicyGroup] {
        store.groups.filter { !testableNames($0).isEmpty }
    }

    private func allTestButton(testableCount: Int) -> some View {
        Button {
            if testingAll { testAllTask?.cancel() } else { testAllGroups() }
        } label: {
            Label(testingAll
                  ? "测速中 \(testAllDone)/\(testAllTotal) 组"
                      + (testAllCurrentGroup.isEmpty
                         ? "" : " · \(testAllCurrentGroup)")
                      + " · 点按取消"
                  : "全部测速",
                  systemImage: "speedometer")
                .lineLimit(1)
        }
        .buttonStyle(PulsePrimaryButtonStyle())
        .disabled((store.isLoading && !testingAll) || testableCount == 0)
        .accessibilityLabel(testingAll
            ? "全部测速进行中，已完成 \(testAllDone) 组，共 \(testAllTotal) 组"
            : "全部测速")
    }

    private func testAllGroups() {
        // 先快照本轮要测的组：测速中途刷新换了 groups 也不影响本轮。
        let groups = testableGroups
        guard !testingAll, !groups.isEmpty else { return }
        testingAll = true
        testAllDone = 0
        testAllTotal = groups.count
        testAllCurrentGroup = ""
        testAllTask = Task {
            // 同一节点常出现在多个组里，本轮测过就不再重复测：
            // 结果已进 store.testResults，各组展开都能看到。
            var tested: Set<String> = []
            for group in groups {
                if Task.isCancelled { break }
                testAllCurrentGroup = group.name
                let names = testableNames(group)
                    .filter { !tested.contains($0) }
                if !names.isEmpty {
                    testingGroups.insert(group.name)
                    await store.testPolicies(names: names)
                    testingGroups.remove(group.name)
                    tested.formUnion(names)
                }
                testAllDone += 1
            }
            testAllCurrentGroup = ""
            testingAll = false
            testAllTask = nil
        }
    }

    // MARK: 出站模式

    private var modeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "出站模式", trailing: "当前：\(currentMode.title)")
            Picker("出站模式", selection: Binding(
                get: { currentMode },
                set: { newMode in
                    // 分段控件只负责提出切换，确认后才真正执行；
                    // 取消时 get 仍是当前模式，控件自动弹回。
                    if newMode != currentMode { pendingMode = newMode }
                }
            )) {
                ForEach(SurgeOutboundMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: PulseLayout.iconButtonSize)
            .disabled(store.isLoading || store.status == nil)
            Text(currentMode.explanation)
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }

    // MARK: 常用动作（全部测速 + 清 DNS 并排，一级可见）

    private func actionsRow(testableCount: Int) -> some View {
        // 两按钮等宽等高：各占一半、高同主按钮 52。
        HStack(spacing: 8) {
            allTestButton(testableCount: testableCount)
                .frame(maxWidth: .infinity)
            Button {
                confirmingFlushDNS = true
            } label: {
                Label("清除 DNS", systemImage: "trash").lineLimit(1)
            }
            .buttonStyle(PulseSecondaryButtonStyle(
                height: PulseLayout.primaryHeight))
            .frame(maxWidth: .infinity)
            .disabled(store.isLoading || testingAll)
        }
    }

    // MARK: 策略组

    private var visibleGroups: [SurgePolicyGroup] {
        let q = groupQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.groups }
        return store.groups.filter { group in
            group.name.localizedCaseInsensitiveContains(q)
                || (group.selected ?? "").localizedCaseInsensitiveContains(q)
                || group.options.contains {
                    $0.name.localizedCaseInsensitiveContains(q)
                }
        }
    }

    @ViewBuilder
    private func groupsSection(visible: [SurgePolicyGroup]) -> some View {
        SectionHeader(title: "策略组",
                      trailing: store.groups.isEmpty
                          ? nil : "\(visible.count)/\(store.groups.count) 组")
        if !store.groups.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索策略组或节点", text: $groupQuery)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !groupQuery.isEmpty {
                    Button {
                        groupQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: PulseLayout.iconButtonSize,
                                   height: PulseLayout.iconButtonSize)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, PulseLayout.cardPadding)
            .frame(minHeight: PulseLayout.iconButtonSize)
            .plainCard()
        }
        if store.groups.isEmpty {
            Text(store.isLoading ? "正在读取策略组…" : "没有读到策略组，下拉刷新试试。")
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: PulseLayout.menuRowHeight)
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()
        } else if visible.isEmpty {
            Text("没搜到「\(groupQuery)」相关的策略组。")
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: PulseLayout.menuRowHeight)
                .padding(.horizontal, PulseLayout.cardPadding)
                .plainCard()
        } else {
            ForEach(visible) { group in
                groupCard(group)
            }
        }
    }

    private func groupCard(_ group: SurgePolicyGroup) -> some View {
        let expanded = expandedGroups.contains(group.name)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expanded {
                        expandedGroups.remove(group.name)
                    } else {
                        expandedGroups.insert(group.name)
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NexusPalette.accent)
                        .frame(width: 36, height: 36)
                        .background(NexusPalette.accent.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).font(.body).lineLimit(1)
                        Text(groupSubtitle(group))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let selected = group.selected,
                       let result = store.testResults[selected],
                       let latency = result.latencyMs {
                        Text("\(Int(latency.rounded())) ms")
                            .font(.caption.bold()).foregroundStyle(.green)
                            .monospacedDigit()
                    }
                    Text(display(group.selected))
                        .font(.caption.bold())
                        .foregroundStyle(NexusPalette.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(NexusPalette.accent.opacity(0.10), in: Capsule())
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .frame(minHeight: PulseLayout.menuRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.name)，当前走 \(group.selected ?? "未选")")
            .accessibilityHint(expanded ? "收起节点列表" : "展开选择节点")

            if expanded {
                Divider()
                // 大组选项分页渲染：整组几百个选项一次全建会卡展开/滑动。
                let limit = groupVisibleLimit[group.name] ?? 60
                ForEach(Array(group.options.prefix(limit))) { option in
                    optionRow(group: group, option: option)
                }
                if group.options.count > limit {
                    Button("显示更多（已显示 \(limit) / \(group.options.count) 个）") {
                        groupVisibleLimit[group.name] = limit + 60
                    }
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity, minHeight: PulseLayout.iconButtonSize)
                }
                // 展开组每轮渲染只过滤一次选项（大组上千项）。
                let names = testableNames(group)
                Button {
                    testingGroups.insert(group.name)
                    Task {
                        await store.testPolicies(names: names)
                        testingGroups.remove(group.name)
                    }
                } label: {
                    Label(testingGroups.contains(group.name) ? "测速中…" : "测速这一组",
                          systemImage: "speedometer")
                }
                .buttonStyle(PulseSecondaryButtonStyle())
                .disabled(store.isLoading || testingAll
                          || testingGroups.contains(group.name)
                          || names.isEmpty)
                .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
    }

    private func groupSubtitle(_ group: SurgePolicyGroup) -> String {
        var parts: [String] = []
        if let type = group.type, !type.isEmpty { parts.append(type) }
        parts.append("\(group.options.count) 个选项")
        return parts.joined(separator: " · ")
    }

    private func testableNames(_ group: SurgePolicyGroup) -> [String] {
        group.options.filter { !$0.isGroup && $0.enabled }.map(\.name)
    }

    private func optionRow(group: SurgePolicyGroup,
                           option: SurgePolicyOption) -> some View {
        let isSelected = option.name == group.selected
        let result = store.testResults[option.name]
        return Button {
            guard option.enabled, !isSelected else { return }
            pendingSelection = PendingPolicySelection(group: group.name,
                                                      policy: option.name)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: option.isGroup
                      ? "folder" : (isSelected ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isSelected ? NexusPalette.cyan : Color.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                        .font(isSelected ? .body.bold() : .body)
                        .lineLimit(1)
                    if let detail = option.typeDescription, !detail.isEmpty {
                        Text(detail)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let result {
                    Text(resultText(result))
                        .font(.caption.bold())
                        .foregroundStyle(result.isReachable ? Color.green : Color.red)
                        .monospacedDigit()
                }
                if isSelected {
                    Text("当前").font(.caption.bold()).foregroundStyle(NexusPalette.cyan)
                } else if !option.enabled {
                    Text("已停用").font(.caption).foregroundStyle(.secondary)
                } else if option.isGroup {
                    Text("策略组").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: PulseLayout.iconButtonSize)
            .contentShape(Rectangle())
            .opacity(option.enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!option.enabled || isSelected || store.isLoading)
        .accessibilityLabel(option.name + (isSelected ? "，当前选中" : ""))
        .accessibilityHint(isSelected ? "" : "切换到这个节点")
    }

    private func resultText(_ result: SurgePolicyTestResult) -> String {
        if let latency = result.latencyMs {
            return "\(Int(latency.rounded())) ms"
        }
        if result.isReachable { return "已测通" }
        if let message = result.message, !message.isEmpty {
            return "不通 · \(message)"
        }
        return "不通"
    }

    // MARK: 更多信息（折叠懒加载：展开才拉，不拖慢刷新）

    @ViewBuilder
    private var detailsSection: some View {
        SectionHeader(title: "状态详情", trailing: "点开才读取")
        if let features = store.status?.features, !features.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("功能开关").font(.body)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104),
                                              alignment: .leading)],
                          alignment: .leading, spacing: 8) {
                    ForEach(features.keys.sorted(), id: \.self) { name in
                        HStack(spacing: 5) {
                            Circle()
                                .fill(features[name] == true
                                      ? Color.green : Color.secondary)
                                .frame(width: 7, height: 7)
                            Text(name).font(.caption).lineLimit(1)
                            Text(features[name] == true ? "开" : "关")
                                .font(.caption.bold())
                                .foregroundStyle(features[name] == true
                                    ? Color.green : Color.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(NexusPalette.inset, in: Capsule())
                    }
                }
            }
            .padding(PulseLayout.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainCard()
        }
        lazyInfoCard(title: "网络摘要", tool: "get_network_summary",
                     subtitle: "接口、路由器、IPv4/IPv6、DNS 与警告")
        lazyInfoCard(title: "外部资源", tool: "list_external_resources",
                     subtitle: "规则集与脚本的更新状态")
        lazyInfoCard(title: "临时规则", tool: "list_temporary_rules",
                     subtitle: "运行时临时添加的规则")
        lazyInfoCard(title: "脚本", tool: "list_scripts",
                     subtitle: "已加载的脚本清单")
        lazyInfoCard(title: "安全封禁", tool: "list_security_bans",
                     subtitle: "被安全策略封禁的来源")
    }

    private func lazyInfoCard(title: String, tool: String,
                              subtitle: String) -> some View {
        DisclosureGroup {
            if let text = lazyInfo[tool] {
                Text(text)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            } else if lazyLoading.contains(tool) {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取…").font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        } label: {
            Text(title).font(.body)
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
        .simultaneousGesture(TapGesture().onEnded {
            loadLazyInfo(tool)
        })
    }

    private func loadLazyInfo(_ tool: String) {
        guard lazyInfo[tool] == nil, !lazyLoading.contains(tool) else { return }
        lazyLoading.insert(tool)
        Task {
            defer { lazyLoading.remove(tool) }
            do {
                lazyInfo[tool] = try await store.executeTool(
                    name: tool, arguments: [:], isWrite: false)
            } catch {
                lazyInfo[tool] = "读取失败："
                    + ((error as? SurgeMCPError)?.errorDescription
                       ?? FriendlyError.message(for: error))
            }
        }
    }

    // MARK: 最近请求（默认折叠；展开后每 3 秒静默实时刷新）

    private var requestsSection: some View {
        DisclosureGroup(isExpanded: $requestsExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    PulseChip(title: "仅失败", selected: failedOnly) {
                        setFailedOnly(true)
                    }
                    PulseChip(title: "全部", selected: !failedOnly) {
                        setFailedOnly(false)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                        Text("实时").font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("每 3 秒自动刷新")
                }
                if store.requests.isEmpty {
                    Text(emptyRequestsText)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity,
                               minHeight: PulseLayout.menuRowHeight)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(store.requests.prefix(30).enumerated()),
                                id: \.offset) { index, request in
                            if index > 0 { Divider() }
                            requestRow(request)
                        }
                        if store.requests.count > 30 {
                            Divider()
                            Text("只显示最近 30 条（共 \(store.requests.count) 条）")
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity,
                                       minHeight: PulseLayout.iconButtonSize)
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Text("最近请求").font(.headline)
                Spacer()
                if !store.requests.isEmpty {
                    Text("\(store.requests.count) 条")
                        .font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(minHeight: PulseLayout.iconButtonSize)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainCard()
        // 展开且 App 在前台才轮询；收起/切后台自动取消，不耗电不打扰。
        .task(id: "\(requestsExpanded)-\(failedOnly)-\(scenePhase == .active)") {
            guard requestsExpanded, scenePhase == .active,
                  store.isConfigured else { return }
            while !Task.isCancelled {
                await store.loadRequests(failedOnly: failedOnly, silent: true)
                do {
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                } catch { break }
            }
        }
    }

    private var emptyRequestsText: String {
        if store.isLoading { return "正在读取最近请求…" }
        return failedOnly
            ? "最近没有失败的请求，网络看起来正常。"
            : "最近没有请求记录，下拉刷新试试。"
    }

    private func setFailedOnly(_ value: Bool) {
        guard failedOnly != value else { return }
        failedOnly = value
        Task { await store.loadRequests(failedOnly: value) }
    }

    /// REJECT 类是规则主动拦截（去广告等），属正常，不按故障标红。
    private func isRejected(_ request: SurgeRequest) -> Bool {
        (request.policyName ?? "").localizedCaseInsensitiveContains("REJECT")
            || (request.rule ?? "").localizedCaseInsensitiveContains("REJECT")
    }

    private func requestRow(_ request: SurgeRequest) -> some View {
        let rejected = isRejected(request)
        let failed = request.failed && !rejected
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: rejected
                  ? "hand.raised.fill"
                  : (failed ? "xmark.circle.fill" : "checkmark.circle.fill"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(rejected ? Color.orange
                                 : (failed ? Color.red : Color.green))
                .frame(width: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(request.remoteHost.isEmpty ? "（未知域名）" : request.remoteHost)
                    .font(.system(.subheadline, design: .monospaced).weight(.bold))
                    .foregroundStyle(failed ? Color.red : Color.primary)
                    .lineLimit(1)
                Text(requestDetail(request, rejected: rejected, failed: failed))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text("↓ \(bytes(Double(request.inBytes)))")
                Text("↑ \(bytes(Double(request.outBytes)))")
            }
            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 8)
        .frame(minHeight: PulseLayout.menuRowHeight)
        .accessibilityElement(children: .combine)
    }

    private func requestDetail(_ request: SurgeRequest,
                               rejected: Bool, failed: Bool) -> String {
        var parts: [String] = []
        if rejected {
            parts.append("已被规则拦截（正常，如去广告）")
        } else if failed {
            parts.append("连接失败")
        }
        if let method = request.method, !method.isEmpty { parts.append(method) }
        if let policy = request.policyName, !policy.isEmpty {
            parts.append("走 \(policy)")
        }
        if let rule = request.rule, !rule.isEmpty { parts.append("规则 \(rule)") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }
}

// MARK: - 连接设置（全屏编辑；Key 密码框、存钥匙串、不回显明文）

// 不能标 private：设置页（ContentView.swift）也要打开这个连接编辑页，
// private 是文件作用域，跨文件引用编译不过（ContentView:673）。
struct SurgeMCPConfigEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint: String
    @State private var keyInput = ""
    private let hasSavedKey: Bool
    /// newKey 为 nil 表示留空不改已存的 Key。
    private let save: (String, String?) -> Void

    init(endpoint: String, hasSavedKey: Bool,
         save: @escaping (String, String?) -> Void) {
        _endpoint = State(initialValue: endpoint)
        self.hasSavedKey = hasSavedKey
        self.save = save
    }

    private var trimmedEndpoint: String {
        endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var endpointIssue: String? {
        if trimmedEndpoint.isEmpty { return "地址还没填。" }
        guard let url = URL(string: trimmedEndpoint),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return "地址看起来不对，要以 http:// 或 https:// 开头，"
                + "例如 https://主机名:端口/v1/mcp。"
        }
        return nil
    }

    private var keyIssue: String? {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && !hasSavedKey {
            return "Key 还没填。Key 在 Surge 的 MCP 设置里查看。"
        }
        return nil
    }

    private var canSave: Bool { endpointIssue == nil && keyIssue == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("MCP 地址", text: $endpoint,
                              prompt: Text("https://主机名:端口/v1/mcp"))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .frame(minHeight: PulseLayout.iconButtonSize)
                    SecureField(hasSavedKey ? "Key（已保存，留空不改）" : "Key",
                                text: $keyInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: PulseLayout.iconButtonSize)
                } header: {
                    Text("Surge 连接")
                } footer: {
                    Text("地址是 Surge MCP 服务的完整地址；Key 只存在手机钥匙串里，"
                         + "不会显示出来，也不会跟配置一起导出。")
                }
                if let issue = endpointIssue ?? keyIssue {
                    Section {
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).font(.footnote)
                    }
                } else if trimmedEndpoint.lowercased().hasPrefix("http://") {
                    Section {
                        Label("这是明文 http 地址，Key 会明文发送；只建议在局域网/tailnet 内用，公网请用 https。",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).font(.footnote)
                    }
                }
                if hasSavedKey {
                    Section {
                        Button("清除已保存的 Key", role: .destructive) {
                            save(trimmedEndpoint, "")
                            dismiss()
                        }
                        .frame(minHeight: PulseLayout.iconButtonSize)
                    }
                }
            }
            .pulsePage()
            .navigationTitle("Surge 连接设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minWidth: PulseLayout.iconButtonSize,
                               minHeight: PulseLayout.iconButtonSize)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("保存并连接") {
                    let trimmedKey = keyInput
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    save(trimmedEndpoint, trimmedKey.isEmpty ? nil : trimmedKey)
                    dismiss()
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(!canSave)
                .padding(.horizontal, PulseLayout.page)
                .padding(.vertical, 8)
                .background(NexusPalette.pageBackground)
            }
        }
    }
}
