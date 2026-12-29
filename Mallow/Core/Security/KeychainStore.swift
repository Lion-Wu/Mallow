//
//  KeychainStore.swift
//  Mallow
//
//  Created by OpenAI Codex on 2026/01/19.
//

import Foundation
import Security
import Synchronization

struct KeychainStoreError: LocalizedError, Equatable {
    let status: OSStatus

    var errorDescription: String? {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return "\(message) (OSStatus \(status))"
        }
        return "OSStatus \(status)"
    }
}

enum KeychainStore {
    // Detect app-owned writes across an asynchronous snapshot without calling Security on the main actor.
    private static let generation = Mutex<UInt64>(0)
    static var revision: UInt64 { generation.withLock { $0 } }

    /// Delete every app-owned password, including orphaned accounts.
    static func deleteAll(service: String) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        #if os(macOS)
        // The file-based keychain defaults to one match. The iOS data
        // protection keychain deletes all matches and rejects this parameter.
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        #endif
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess { generation.withLock { $0 &+= 1 } }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError(status: status)
        }
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func loadString(service: String, account: String) -> String? {
        try? readString(service: service, account: account)
    }

    /// Transaction recovery must distinguish missing items from inaccessible ones.
    static func readString(service: String, account: String) throws -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = kCFBooleanTrue

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainStoreError(status: status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainStoreError(status: errSecDecode)
        }
        return value
    }

    @discardableResult
    static func saveString(
        _ value: String,
        service: String,
        account: String
    ) -> Result<Void, KeychainStoreError> {
        let data = Data(value.utf8)

        let itemQuery = baseQuery(service: service, account: account)
        var attributes: [String: Any] = [kSecValueData as String: data]
        #if os(iOS) || os(visionOS)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        #endif
        let updateStatus = SecItemUpdate(
            itemQuery as CFDictionary,
            attributes as CFDictionary
        )
        if updateStatus == errSecSuccess {
            generation.withLock { $0 &+= 1 }
            return .success(())
        }
        guard updateStatus == errSecItemNotFound else {
            return .failure(KeychainStoreError(status: updateStatus))
        }

        let addQuery = itemQuery.merging(attributes) { _, value in value }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            return .failure(KeychainStoreError(status: addStatus))
        }
        generation.withLock { $0 &+= 1 }
        return .success(())
    }

    @discardableResult
    static func delete(
        service: String,
        account: String
    ) -> Result<Void, KeychainStoreError> {
        let query = baseQuery(service: service, account: account)
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess { generation.withLock { $0 &+= 1 } }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            return .failure(KeychainStoreError(status: status))
        }
        return .success(())
    }
}
