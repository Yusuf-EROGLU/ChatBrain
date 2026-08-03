import Foundation
import Security

enum KeychainError: LocalizedError {
    case saveFailed(OSStatus)
    case deleteFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .saveFailed(let status):
            return "Couldn't write the key to the Keychain (\(message(for: status)))"
        case .deleteFailed(let status):
            return "Couldn't delete the key from the Keychain (\(message(for: status)))"
        }
    }

    private func message(for status: OSStatus) -> String {
        SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
    }
}

/// Keeps the API key in the Keychain.
///
/// The key is never written to `UserDefaults` or to a file. The class used is
/// `kSecClassGenericPassword`; because the app is unsandboxed, reaching the user's login
/// keychain needs no additional entitlement.
///
/// **Development note:** the project is ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`), so the code
/// signature changes on every build and macOS may treat the app as a new program and ask for
/// access. Shipping with a real signing identity removes that prompt.
enum KeychainStore {
    static let anthropicService = "com.yusuf.chatbrain.anthropic"
    static let defaultAccount = "api-key"

    static func save(
        _ value: String,
        service: String = anthropicService,
        account: String = defaultAccount
    ) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try delete(service: service, account: account)
            return
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: Data(trimmed.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError.saveFailed(updateStatus)
        }

        let addStatus = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.saveFailed(addStatus)
        }
    }

    static func read(
        service: String = anthropicService,
        account: String = defaultAccount
    ) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)
        else { return nil }

        return value.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    static func delete(
        service: String = anthropicService,
        account: String = defaultAccount
    ) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.deleteFailed(status)
        }
    }

    static func hasKey(
        service: String = anthropicService,
        account: String = defaultAccount
    ) -> Bool {
        read(service: service, account: account) != nil
    }
}
