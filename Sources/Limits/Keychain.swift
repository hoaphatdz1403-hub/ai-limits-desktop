import Foundation
import LimitsCore
import Security

/// Keep each secret in the login keychain under the public application's own service.
/// Calls run outside the main actor because macOS can display an access prompt.
enum Keychain {
    private static let service = "app.ai-limits.desktop.keys"

    private static func query(_ account: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account.uuidString]
    }

    static func save(_ secret: String, for account: UUID) async throws {
        guard !secret.isEmpty, secret.utf8.count <= 16384,
              secret.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }) else {
            throw FetchError.forbidden("Проверьте ключ. Скопируйте его целиком без пробелов и сокращений.")
        }
        let base = query(account)
        let fields = [kSecValueData as String: Data(secret.utf8)]
        var status = SecItemUpdate(base as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = Data(secret.utf8)
            item[kSecAttrLabel as String] = "AI Limits Desktop"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw FetchError.locked("Связка ключей macOS не сохранила ключ. Проверьте доступ и повторите попытку.")
        }
    }

    static func read(_ account: UUID) async throws -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let secret = String(data: data, encoding: .utf8), !secret.isEmpty else {
            throw FetchError.locked("Нет доступа к Связке ключей macOS. Разрешите доступ и нажмите «Обновить».")
        }
        return secret
    }

    @discardableResult
    static func delete(_ account: UUID) async -> Bool {
        let status = SecItemDelete(query(account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
