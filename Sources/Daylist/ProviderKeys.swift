import DaylistCore
import Foundation
import Security

struct ProviderKeys {
    let read: (CustomAIProvider) throws -> String
    let insert: (CustomAIProvider, String) throws -> Void
    let remove: (CustomAIProvider) -> Void

    static let keychain = ProviderKeys { provider in
        var query = try keychainItem(for: provider)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw DaylistError.message("Couldn’t read the API key. Save it again in Settings → AI provider.")
        }
        return key
    } insert: { provider, key in
        var item = try keychainItem(for: provider)
        item[kSecAttrLabel as String] = "Daylist AI provider API key"
        item[kSecValueData as String] = Data(key.utf8)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw DaylistError.message("Couldn’t save the API key to macOS Keychain.")
        }
    } remove: { provider in
        guard let query = try? keychainItem(for: provider) else { return }
        SecItemDelete(query as CFDictionary)
    }

    private static func keychainItem(for provider: CustomAIProvider) throws -> [String: Any] {
        guard let identifier = provider.credentialID else {
            throw DaylistError.message("Save the API key in Settings → AI provider.")
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.daylist.mac.ai-provider",
            kSecAttrAccount as String: identifier.uuidString + " " + provider.baseURL
        ]
    }
}
