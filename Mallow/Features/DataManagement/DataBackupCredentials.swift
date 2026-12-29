import Foundation

nonisolated struct DataBackupCredential: Codable, Equatable, Sendable {
    let presetID: UUID
    let value: String
}

nonisolated enum DataBackupCredentials {
    private static var service: String { Bundle.main.bundleIdentifier ?? "Mallow" }

    static func read(presetIDs: Set<UUID>, service: String = service) throws -> [DataBackupCredential] {
        return try presetIDs.sorted { $0.uuidString < $1.uuidString }.compactMap { id in
            let account = ChatAPIKeyStore.account(forChatServerPresetID: id)
            guard let value = try KeychainStore.readString(service: service, account: account) else { return nil }
            return DataBackupCredential(presetID: id, value: value)
        }
    }

    static func write(_ values: [DataBackupCredential], removing ids: Set<UUID>) throws {
        for id in ids {
            try KeychainStore.delete(service: service, account: ChatAPIKeyStore.account(forChatServerPresetID: id)).get()
        }
        for credential in values {
            try KeychainStore.saveString(credential.value, service: service,
                account: ChatAPIKeyStore.account(forChatServerPresetID: credential.presetID)).get()
        }
    }

    static func restore(_ original: [DataBackupCredential], changedIDs: Set<UUID>) throws {
        let values = Dictionary(uniqueKeysWithValues: original.map { ($0.presetID, $0.value) })
        var errors: [String] = []
        for id in changedIDs {
            let account = ChatAPIKeyStore.account(forChatServerPresetID: id)
            let result: Result<Void, KeychainStoreError>
            if let value = values[id] {
                result = KeychainStore.saveString(value, service: service, account: account)
            } else {
                result = KeychainStore.delete(service: service, account: account)
            }
            if case .failure(let error) = result { errors.append(error.localizedDescription) }
        }
        if !errors.isEmpty { throw DataBackupError.credentialRollback(errors.joined(separator: "\n")) }
    }
}
