import SwiftUI
import UIKit

/// SSH 页：内置终端（纯 Swift SSH 子集，见 SSHClient.swift 限制说明）+
/// 原有的复制命令 / 唤起 SSH App / 端口测试。
struct SSHView: View {
    @EnvironmentObject var store: ServerStore
    @State var server: ServerNode
    @StateObject private var session = SSHSession()
    @State private var password = ""
    @State private var savePassword = false
    @State private var input = ""
    @State private var testing = false
    @State private var testResult = ""
    @State private var copied = false
    @State private var copiedKey = false
    @State private var hasIdentity = false
    @State private var confirmingResetPin = false
    @State private var confirmingDeleteKey = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 44, height: 44)
                        .background(Color.accentColor.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: PulseLayout.insetRadius))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name).font(.headline).lineLimit(1)
                        Text(server.sshCommand)
                            .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    StatusPill(online: session.connected).equatable()
                }
                .frame(minHeight: PulseLayout.menuRowHeight)
            }
            Section("连接") {
                TextField("主机 / IP", text: $server.host).autocapitalization(.none)
                TextField("用户名", text: $server.sshUser).autocapitalization(.none)
                Stepper("端口 \(server.sshPort)", value: $server.sshPort, in: 1...65535)
                Picker("认证方式", selection: $server.sshAuthMethod) {
                    Text("密码").tag("password")
                    Text("密钥（ed25519）").tag("key")
                }
                if server.sshAuthMethod == "password" {
                    SecureField("SSH 密码", text: $password)
                    Toggle("保存密码到钥匙串", isOn: $savePassword)
                }
            }
            if server.sshAuthMethod == "key" {
                Section("密钥") {
                    if hasIdentity, let line = SSHIdentity.publicKeyLine(serverID: server.id) {
                        Text(line).font(.caption.monospaced()).textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = line
                            copiedKey = true
                        } label: {
                            Label(copiedKey ? "已复制公钥" : "复制公钥", systemImage: "doc.on.doc")
                        }
                        Text("把公钥加到服务器 ~/.ssh/authorized_keys 后再连接。私钥只存本机钥匙串，不导出。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("删除密钥", role: .destructive) { confirmingDeleteKey = true }
                    } else {
                        Button("生成 ed25519 密钥") {
                            SSHIdentity.generate(serverID: server.id)
                            hasIdentity = true
                        }
                    }
                }
            }
            Section("内置终端") {
                HStack(spacing: 10) {
                    Circle().fill(session.connected ? Color.green : session.connecting ? Color.orange : Color.gray)
                        .frame(width: 9, height: 9)
                    Text(session.status).font(.footnote)
                    Spacer()
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
                if session.connected || session.connecting {
                    Button("断开连接", role: .destructive) { session.disconnect() }
                        .buttonStyle(PulseSecondaryButtonStyle())
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                } else {
                    Button("连接") { connect() }
                        .buttonStyle(PulsePrimaryButtonStyle())
                        .disabled(server.sshTarget.trimmingCharacters(in: .whitespaces).isEmpty)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
                if !session.output.isEmpty || session.connected {
                    terminalOutput
                    quickKeys
                    HStack {
                        TextField("输入命令，回车发送", text: $input)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .font(.system(.body, design: .monospaced))
                            .focused($inputFocused)
                            .onSubmit { submitInput() }
                        Button("发送") { submitInput() }
                            .font(.subheadline.bold())
                            .frame(width: 72, height: PulseLayout.iconButtonSize)
                            .background(Color.accentColor.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
                            .contentShape(Rectangle())
                            .disabled(!session.connected)
                    }
                }
                Text("内置终端是纯 Swift 实现的 SSH 子集：curve25519 + AES-GCM、密码/键盘交互/ed25519 密钥登录、80×24 PTY。输出为 ANSI 简化渲染，vim/htop 等全屏程序会花屏；不支持跳板机、SFTP、端口转发和 rekey（长会话断开重连即可）。ed25519/ecdsa/RSA 主机密钥都会验签并固定指纹。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let pin = SSHKeychain.hostPin(host: server.sshTarget, port: server.sshPort) {
                    HStack {
                        Text("已固定主机指纹").font(.footnote)
                        Spacer()
                        Text(pin).font(.caption2.monospaced()).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Button("重置主机指纹", role: .destructive) { confirmingResetPin = true }
                }
            }
            Section("命令") {
                Text(server.sshCommand).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = server.sshCommand
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制 SSH 命令", systemImage: "doc.on.doc")
                }
                Button { openSSH() } label: {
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
                Button("保存连接设置") { save() }
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
        }
        .pulsePage()
        .navigationTitle("SSH 终端")
        .onAppear {
            hasIdentity = SSHIdentity.privateKey(serverID: server.id) != nil
            if let saved = SSHKeychain.password(serverID: server.id) {
                password = saved
                savePassword = true
            }
        }
        .onDisappear { session.disconnect() }
        .alert("信任这台主机？", isPresented: Binding(
            get: { session.pendingHostKey != nil },
            set: { if !$0 { session.confirmHostKey(accept: false) } }
        )) {
            Button("信任并连接") { session.confirmHostKey(accept: true) }
            Button("取消", role: .cancel) { session.confirmHostKey(accept: false) }
        } message: {
            Text("首次连接，主机指纹如下。最好和服务器上 ssh-keygen -lf 的结果核对一致再信任，之后指纹变化会被拦截。\n\n\(session.pendingHostKey ?? "")")
        }
        .confirmationDialog("删除这台服务器的密钥？", isPresented: $confirmingDeleteKey,
                            titleVisibility: .visible) {
            Button("删除密钥", role: .destructive) {
                SSHIdentity.delete(serverID: server.id)
                hasIdentity = false
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("私钥删掉不能恢复；服务器 authorized_keys 里的旧公钥也要手动移除，之后需重新生成并添加。")
        }
        .confirmationDialog("重置主机指纹？", isPresented: $confirmingResetPin, titleVisibility: .visible) {
            Button("重置", role: .destructive) {
                SSHKeychain.setHostPin(nil, host: server.sshTarget, port: server.sshPort)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只在服务器确实换了主机密钥时重置。下次连接会重新让你确认指纹。")
        }
    }

    var terminalOutput: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(session.output.isEmpty ? " " : session.output)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .id("terminal-bottom")
            }
            .frame(height: 320)
            .padding(8)
            .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.green)
            .onChange(of: session.output) { _ in
                proxy.scrollTo("terminal-bottom", anchor: .bottom)
            }
        }
    }

    var quickKeys: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                keyButton("Ctrl+C") { session.sendBytes(Data([0x03])) }
                keyButton("Ctrl+D") { session.sendBytes(Data([0x04])) }
                keyButton("Tab") { session.sendBytes(Data([0x09])) }
                keyButton("Esc") { session.sendBytes(Data([0x1B])) }
                keyButton("↑") { session.sendText("\u{1B}[A") }
                keyButton("↓") { session.sendText("\u{1B}[B") }
                keyButton("←") { session.sendText("\u{1B}[D") }
                keyButton("→") { session.sendText("\u{1B}[C") }
            }
        }
    }

    func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.monospaced().bold())
            .frame(minWidth: 56, minHeight: PulseLayout.iconButtonSize)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: PulseLayout.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: PulseLayout.controlRadius)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1))
            .contentShape(Rectangle())
            .disabled(!session.connected)
    }

    func connect() {
        save()
        if server.sshAuthMethod == "password" {
            SSHKeychain.setPassword(savePassword ? password : nil, serverID: server.id)
        }
        session.connect(server: server, password: password)
        inputFocused = true
    }

    func submitInput() {
        guard session.connected else { return }
        session.sendText(input + "\r")
        input = ""
    }

    func save() {
        // 点「保存」也要存密码，不能只有点「连接」时才存。
        if server.sshAuthMethod == "password" {
            SSHKeychain.setPassword(savePassword ? password : nil, serverID: server.id)
        }
        if let i = store.servers.firstIndex(where: { $0.id == server.id }) {
            store.servers[i].host = server.host
            store.servers[i].sshUser = server.sshUser
            store.servers[i].sshPort = server.sshPort
            store.servers[i].sshAuthMethod = server.sshAuthMethod
        }
    }

    func openSSH() {
        save()
        let user = server.sshUser.isEmpty ? "root" : server.sshUser
        // IPv6 主机在 URL 里要加方括号。
        let target = server.sshTarget.contains(":") && !server.sshTarget.hasPrefix("[")
            ? "[\(server.sshTarget)]" : server.sshTarget
        let text = "ssh://\(user)@\(target):\(server.sshPort)"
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
