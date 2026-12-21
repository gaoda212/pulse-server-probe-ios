import SwiftUI

/// 面板多节点自动发现导入：从哪吒 / Komari / Beszel 拉节点列表，勾选后批量导入。
struct PanelImportView: View {
    @EnvironmentObject var store: ServerStore
    @Environment(\.dismiss) var dismiss
    @State private var kind: ProbeKind = .komari
    @State private var panelURL = ""
    @State private var token = ""
    @State private var siteID: UUID?
    @State private var nodes: [DiscoveredNode] = []
    @State private var selected: Set<String> = []
    @State private var fetching = false
    @State private var message = ""

    var body: some View {
        Form {
            Section("面板") {
                Picker("类型", selection: $kind) {
                    Text(ProbeKind.nezha.rawValue).tag(ProbeKind.nezha)
                    Text(ProbeKind.komari.rawValue).tag(ProbeKind.komari)
                    Text(ProbeKind.beszel.rawValue).tag(ProbeKind.beszel)
                }
                TextField("面板地址（域名即可）", text: $panelURL)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                SecureField("Token / API Key（可选）", text: $token)
                Picker("导入到站点", selection: Binding(
                    get: { siteID ?? store.currentSite?.id ?? UUID() },
                    set: { siteID = $0 }
                )) {
                    ForEach(store.sites) { site in Text(site.name).tag(site.id) }
                }
                Button {
                    Task { await fetch() }
                } label: {
                    Label(fetching ? "拉取中…" : "拉取节点列表", systemImage: "arrow.down.circle")
                }
                .disabled(fetching || panelURL.trimmingCharacters(in: .whitespaces).isEmpty)
                if !message.isEmpty {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !nodes.isEmpty {
                Section("节点（已选 \(selected.count)/\(nodes.count)）") {
                    HStack {
                        Button("全选") { selected = Set(nodes.map(\.id)) }
                        Spacer()
                        Button("全不选") { selected = [] }
                    }
                    ForEach(nodes) { node in
                        HStack {
                            Image(systemName: selected.contains(node.id)
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(node.id) ? .green : .secondary)
                            VStack(alignment: .leading) {
                                Text(node.name)
                                Text([node.host, node.group].filter { !$0.isEmpty }
                                        .joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let online = node.online {
                                Text(online ? "在线" : "离线")
                                    .font(.caption)
                                    .foregroundStyle(online ? .green : .red)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if selected.contains(node.id) { selected.remove(node.id) }
                            else { selected.insert(node.id) }
                        }
                    }
                }
                Section {
                    Button("导入选中的 \(selected.count) 台") { importSelected() }
                        .bold()
                        .disabled(selected.isEmpty)
                    Text("已存在的同面板节点会自动跳过，不会重复导入。Token 会存到导入的每台服务器上。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("从面板导入节点")
        .onAppear {
            if panelURL.isEmpty, let site = store.currentSite, !site.baseURL.isEmpty {
                panelURL = site.baseURL
                token = site.token
            }
            siteID = store.currentSite?.id
        }
    }

    func fetch() async {
        fetching = true
        defer { fetching = false }
        message = ""
        do {
            nodes = try await ProbeClient.discover(kind: kind, panelURL: panelURL, token: token)
            selected = Set(nodes.map(\.id))
            message = "找到 \(nodes.count) 个节点，默认全选"
        } catch {
            nodes = []
            selected = []
            message = "拉取失败：\(FriendlyError.message(for: error))"
        }
    }

    func importSelected() {
        let picked = nodes.filter { selected.contains($0.id) }
        message = store.importDiscovered(nodes: picked, kind: kind, panelURL: panelURL,
                                         token: token, siteID: siteID)
        nodes = []
        selected = []
    }
}
