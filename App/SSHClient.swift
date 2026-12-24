import Foundation
import Security

// 内置 SSH 终端已移除（只看数据、不做运维）；只保留 SSHKeychain，
// OpsNotifier 的通知渠道密钥存这里。service 名保持不变，已存的密钥不用迁移。

// MARK: - Keychain（密码 / 私钥 / 主机指纹只存这里，不明文落盘）

enum SSHKeychain {
    private static let service = "com.example.pulse.ssh"

    static func get(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func set(_ data: Data?, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard let data else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attrs: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func password(serverID: UUID) -> String? {
        get(account: "password:\(serverID.uuidString)")
            .map { String(decoding: $0, as: UTF8.self) }
    }
    static func setPassword(_ password: String?, serverID: UUID) {
        set(password.flatMap { $0.isEmpty ? nil : Data($0.utf8) },
            account: "password:\(serverID.uuidString)")
    }
    static func hostPin(host: String, port: Int) -> String? {
        get(account: "hostkey:\(host.lowercased()):\(port)")
            .map { String(decoding: $0, as: UTF8.self) }
    }
    static func setHostPin(_ fingerprint: String?, host: String, port: Int) {
        set(fingerprint.map { Data($0.utf8) }, account: "hostkey:\(host.lowercased()):\(port)")
    }
}
