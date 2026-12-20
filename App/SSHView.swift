import SwiftUI
import UIKit

/// SSH 入口：复制命令、唤起已装的 SSH App、测端口连通。
/// 内置终端未做，不冒充。
struct SSHView: View {
    @EnvironmentObject var store: ServerStore
    @State var server: ServerNode
    @State private var testing = false
    @State private var testResult = ""
    @State private var copied = false

    var body: some View {
        Form {
            Section("连接") {
                TextField("主机 / IP", text: $server.host).autocapitalization(.none)
                TextField("用户名", text: $server.sshUser).autocapitalization(.none)
                Stepper("端口 \(server.sshPort)", value: $server.sshPort, in: 1...65535)
            }
            Section("命令") {
                Text(server.sshCommand).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = server.sshCommand
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制 SSH 命令", systemImage: "doc.on.doc")
                }
                Button {
                    openSSH()
                } label: {
                    Label("用 SSH App 打开", systemImage: "terminal")
                }
            }
            Section("连通测试") {
                Button {
                    Task { await test() }
                } label: {
                    Label(testing ? "测试中…" : "测试端口", systemImage: "bolt.horizontal")
                }
                .disabled(testing)
                if !testResult.isEmpty { Text(testResult).font(.footnote) }
            }
            Section {
                Text("保存后用户名/端口会记在这台服务器上。内置终端还没做，先用复制命令或已装的 SSH App（如 Termius、Blink）。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("保存") { save() }
            }
        }
        .navigationTitle("SSH · \(server.name)")
    }

    func save() {
        if let i = store.servers.firstIndex(where: { $0.id == server.id }) {
            store.servers[i].host = server.host
            store.servers[i].sshUser = server.sshUser
            store.servers[i].sshPort = server.sshPort
        }
    }

    func openSSH() {
        save()
        let user = server.sshUser.isEmpty ? "root" : server.sshUser
        let text = "ssh://\(user)@\(server.sshTarget):\(server.sshPort)"
        if let url = URL(string: text) {
            UIApplication.shared.open(url)
        }
    }

    func test() async {
        testing = true
        defer { testing = false }
        let start = Date()
        do {
            try await ProbeClient.tcp(host: server.sshTarget, port: server.sshPort)
            testResult = "端口通，\(Int(Date().timeIntervalSince(start) * 1000)) ms"
        } catch {
            testResult = "不通：\(error.localizedDescription)"
        }
    }
}
