import Foundation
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
            SSHKeychain.set(Data(legacy.utf8), account: "notify:\(key)")
            UserDefaults.standard.removeObject(forKey: key)
            return legacy
        }
        return ""
    }
    static func setSecret(_ key: String, _ value: String) {
        SSHKeychain.set(value.isEmpty ? nil : Data(value.utf8), account: "notify:\(key)")
        UserDefaults.standard.removeObject(forKey: key)
    }

    static func send(title: String, body: String) {
        let text = "\(title)\n\(body)"
        let hook = secret("notifyWebhook")
        if let url = URL(string: hook), !hook.isEmpty {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["title": title, "body": body, "text": text])
            URLSession.shared.dataTask(with: req).resume()
        }
        let token = secret("notifyTgToken"), chat = secret("notifyTgChat")
        if !token.isEmpty, !chat.isEmpty,
           let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") {
            var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["chat_id": chat, "text": text])
            URLSession.shared.dataTask(with: req).resume()
        }
        let bark = secret("notifyBark")
        if !bark.isEmpty {
            // urlPathAllowed 放行 / ? 会把标题里的斜杠变成路径分隔，必须收紧。
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let t = title.addingPercentEncoding(withAllowedCharacters: allowed) ?? title
            let b = body.addingPercentEncoding(withAllowedCharacters: allowed) ?? body
            if let url = URL(string: bark.hasSuffix("/") ? bark + "\(t)/\(b)" : bark + "/\(t)/\(b)") {
                URLSession.shared.dataTask(with: url).resume()
            }
        }
    }
}

// MARK: - 通知渠道设置页

struct NotifyChannelsView: View {
    // 含 Token/Key，只存钥匙串（OpsNotifier.secret/setSecret），不明文存 UserDefaults。
    @State private var webhook = ""
    @State private var tgToken = ""
    @State private var tgChat = ""
    @State private var bark = ""
    @State private var sent = false
    var body: some View {
        Form {
            Section("Webhook") {
                TextField("https://… 接收 JSON {title,body}", text: $webhook)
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
            Button(sent ? "已发送测试" : "发送测试通知") {
                OpsNotifier.send(title: "Nexus 测试", body: "通知渠道已接通")
                sent = true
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
        .onChange(of: webhook) { OpsNotifier.setSecret("notifyWebhook", $0) }
        .onChange(of: tgToken) { OpsNotifier.setSecret("notifyTgToken", $0) }
        .onChange(of: tgChat) { OpsNotifier.setSecret("notifyTgChat", $0) }
        .onChange(of: bark) { OpsNotifier.setSecret("notifyBark", $0) }
    }
}
