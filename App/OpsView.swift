import SwiftUI

// 通知渠道：只看数据、不做运维后本文件只保留告警转发（OpsNotifier）与其设置页，
// ContentView 的通知渠道入口和 Store 的告警转发都在用。

// MARK: - 通知渠道（Webhook / Telegram / Bark，告警同步转发）

enum OpsNotifier {
    /// 通知渠道含 Bot Token / Bark Key，只存钥匙串；旧版本存 UserDefaults 的读到就迁移并删掉明文。
    static func secret(_ key: String) -> String {
        if let data = SSHKeychain.get(account: "notify:\(key)") {
            return String(decoding: data, as: UTF8.self)
        }
        if let legacy = UserDefaults.standard.string(forKey: key), !legacy.isEmpty {
            // 钥匙串写成功才删明文，写失败保留旧值下次再迁，不丢密钥。
            if SSHKeychain.set(Data(legacy.utf8), account: "notify:\(key)") {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return legacy
        }
        return ""
    }
    static func setSecret(_ key: String, _ value: String) {
        SSHKeychain.set(value.isEmpty ? nil : Data(value.utf8), account: "notify:\(key)")
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// 返回实际发出的渠道数（0 = 没填渠道）；只校验地址格式，
    /// 对端是否收到以渠道为准，不假装已送达。
    /// 有界发送：不用 URLSession.shared 无界下载响应体，
    /// webhook 对端异常返回大 body 时不吃内存（只看发出，不读内容）。
    private static func fireAndForget(_ request: URLRequest) {
        Task {
            _ = try? await BoundedHTTP.shared.fetch(
                request, limit: 64 * 1024, truncate: true)
        }
    }

    @discardableResult
    static func send(title: String, body: String) -> Int {
        var sent = 0
        let text = "\(title)\n\(body)"
        let hook = secret("notifyWebhook")
        if let url = URL(string: hook), !hook.isEmpty,
           url.scheme == "https" || url.scheme == "http", url.host != nil {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["title": title, "body": body, "text": text])
            fireAndForget(req)
            sent += 1
        }
        let token = secret("notifyTgToken"), chat = secret("notifyTgChat")
        // token 进 URL 路径段：收紧编码，斜杠/问号不能改掉请求路径。
        let tokenAllowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-._~:"))
        if !token.isEmpty, !chat.isEmpty,
           let encoded = token.addingPercentEncoding(withAllowedCharacters: tokenAllowed),
           let url = URL(string: "https://api.telegram.org/bot\(encoded)/sendMessage") {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["chat_id": chat, "text": text])
            fireAndForget(req)
            sent += 1
        }
        let bark = secret("notifyBark")
        if !bark.isEmpty {
            // urlPathAllowed 放行 / ? 会把标题里的斜杠变成路径分隔，必须收紧。
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let t = title.addingPercentEncoding(withAllowedCharacters: allowed) ?? title
            let b = body.addingPercentEncoding(withAllowedCharacters: allowed) ?? body
            if let url = URL(string: bark.hasSuffix("/") ? bark + "\(t)/\(b)" : bark + "/\(t)/\(b)"),
               url.scheme == "https" || url.scheme == "http", url.host != nil {
                fireAndForget(URLRequest(url: url))
                sent += 1
            }
        }
        return sent
    }
}

// MARK: - 通知渠道设置页

struct NotifyChannelsView: View {
    // 含 Token/Key，只存钥匙串（OpsNotifier.secret/setSecret），不明文存 UserDefaults。
    @State private var webhook = ""
    @State private var tgToken = ""
    @State private var tgChat = ""
    @State private var bark = ""
    @State private var sentText = ""
    var body: some View {
        Form {
            Section("Webhook") {
                // Webhook 地址常带密钥参数，用密码框不回显。
                SecureField("https://… 接收 JSON {title,body}", text: $webhook)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Section("Telegram") {
                SecureField("Bot Token", text: $tgToken).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Chat ID", text: $tgChat).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Section("Bark") {
                SecureField("https://api.day.app/你的Key", text: $bark)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Button(sentText.isEmpty ? "发送测试通知" : sentText) {
                saveAll()
                let count = OpsNotifier.send(title: "Nexus 测试", body: "通知渠道已接通")
                sentText = count == 0 ? "还没填任何渠道"
                    : "已发往 \(count) 个渠道，查收确认"
            }
            .frame(minHeight: PulseLayout.iconButtonSize)
            Text("离线/恢复/阈值/到期告警会同步转发到已填渠道。Token/Key 只存本机钥匙串。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .pulsePage()
        .navigationTitle("通知渠道")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            webhook = OpsNotifier.secret("notifyWebhook")
            tgToken = OpsNotifier.secret("notifyTgToken")
            tgChat = OpsNotifier.secret("notifyTgChat")
            bark = OpsNotifier.secret("notifyBark")
        }
        // 不逐字写钥匙串（每次按键一次 SecItemUpdate，且 onAppear
        // 回填也会触发）；离开页面/发测试时统一保存。
        .onDisappear { saveAll() }
    }

    private func saveAll() {
        OpsNotifier.setSecret("notifyWebhook", webhook)
        OpsNotifier.setSecret("notifyTgToken", tgToken)
        OpsNotifier.setSecret("notifyTgChat", tgChat)
        OpsNotifier.setSecret("notifyBark", bark)
    }
}
