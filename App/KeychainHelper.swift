import Foundation
import Security

/// 通用钥匙串存取（字符串值），供服务器 Token、Surge MCP Key 等敏感信息使用。
/// 敏感信息只存这里，不明文落 UserDefaults / 文件。
enum KeychainHelper {
    private static let service = "com.example.pulse"

    /// 保存字符串。传空字符串等同于删除该 key。返回是否成功。
    @discardableResult
    static func save(_ value: String, key: String) -> Bool {
        if value.isEmpty {
            return delete(key: key)
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        // AfterFirstUnlockThisDeviceOnly：重启后首次解锁即可读，
        // 不随备份迁移到别的设备；update 时一并写 accessible，
        // 旧版已存的 WhenUnlocked 条目下次保存即迁移过来。
        let attrs: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// 读取字符串；不存在或读取失败返回 nil。
    static func load(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// 删除指定 key；不存在视为成功，其余失败如实返回，
    /// 不能假报已清除（钥匙串里还在，下次读又复活）。
    @discardableResult
    static func delete(key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// 是否已存有值（save 传空等同删除，所以存在即非空）。
    /// 只查存在性、不把密钥本身读进内存：界面每次出现都会查
    /// isConfigured，没必要为此复制一份密钥。
    static func hasValue(key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }
}
