import Foundation

/// The store replacement commits the import. Only file and preset identifiers
/// reach the journal. Rollback secrets stay in operation-scoped Keychain items.
nonisolated enum DataImportTransaction {
    static let fileName = "DataImportTransaction.json"
    private static var service: String { Bundle.main.bundleIdentifier ?? "Mallow" }

    private struct Journal: Codable {
        let operationID: UUID
        let changedIDs: Set<UUID>
        let previousIDs: Set<UUID>
        let documents: [DocumentImport]
        var writing = false

        func account(_ id: UUID) -> String { "import_rollback.\(operationID).\(id)" }

        func save() throws {
            try JSONEncoder().encode(self).write(to: journalURL, options: .atomic)
        }

        func discard() throws {
            for id in previousIDs {
                try KeychainStore.delete(service: service, account: account(id)).get()
            }
            try FileManager.default.removeItem(at: journalURL)
        }
    }

    private static var journalURL: URL {
        StartupPersistentStore.defaultURL.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    static var hasPendingTransaction: Bool {
        FileManager.default.fileExists(atPath: journalURL.path)
    }

    static func recoverInterruptedImport() throws {
        guard hasPendingTransaction else { return }
        let data = try Data(contentsOf: journalURL)
        var journal = try JSONDecoder().decode(Journal.self, from: data)
        if journal.writing, try StartupPersistentStore.replacementID() != journal.operationID {
            if !journal.documents.isEmpty {
                let root = try DocumentImport.directory()
                for document in journal.documents { try document.rollback(in: root) }
            }
            let previous = try journal.previousIDs.map { id in
                guard let value = try KeychainStore.readString(service: service, account: journal.account(id)) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return DataBackupCredential(presetID: id, value: value)
            }
            try DataBackupCredentials.restore(previous, changedIDs: journal.changedIDs)
            // A restart during cleanup must not attempt a second rollback with missing items.
            journal.writing = false
            try journal.save()
        }
        try journal.discard()
    }

    static func begin(operationID: UUID, preview: DataImportPreview) throws {
        try recoverInterruptedImport()
        let credentials = preview.merged.credentials.filter { !preview.original.snapshot.credentials.contains($0) }
        let removedIDs = preview.removedCredentialIDs
        let changedIDs = removedIDs.union(credentials.map(\.presetID))
        guard !changedIDs.isEmpty || !preview.documents.isEmpty else { return }
        let previous = try DataBackupCredentials.read(presetIDs: changedIDs)
        var journal = Journal(operationID: operationID, changedIDs: changedIDs,
            previousIDs: Set(previous.map(\.presetID)), documents: preview.documents)
        try journal.save()
        do {
            for item in previous {
                try KeychainStore.saveString(item.value, service: service, account: journal.account(item.presetID)).get()
            }
            journal.writing = true
            try journal.save()
            if !preview.documents.isEmpty {
                let root = try DocumentImport.directory()
                for document in preview.documents { try document.install(from: preview.incoming.documents, in: root) }
            }
            try DataBackupCredentials.write(credentials, removing: removedIDs)
        } catch {
            try recoverInterruptedImport()
            throw error
        }
    }

    static func finish() throws {
        guard hasPendingTransaction else { return }
        let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
        guard try StartupPersistentStore.replacementID() == journal.operationID else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try journal.discard()
    }
}
