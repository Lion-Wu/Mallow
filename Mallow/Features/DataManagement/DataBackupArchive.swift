import Foundation

nonisolated enum DataBackupArchive {
    struct PasswordRequired: Error {}

    static func read(_ url: URL, password: String? = nil) throws -> DataBackupReadResult {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("DataExport-" + UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do { try manager.removeItem(at: directory) }
            catch { print("Could not remove backup workspace: \(error)") }
        }
        let contents = BackupContents(directory: directory)
        try BackupZIP.read(url, password: password, into: contents)
        return try contents.recover()
    }
}

/// Archive paths never select a document's temporary filename.
/// Metadata and credentials go directly from the decoder to memory.
nonisolated final class BackupContents {
    static let metadataLimit: UInt64 = 16 * 1024 * 1024
    private let directory: URL
    private let storeName = "Stores/" + StartupPersistentStore.defaultURL.lastPathComponent
    private var manifest: Data?
    private var credentials: [DataBackupCredential]?
    private var documents: [String: StagedDocument] = [:]
    private var seen = Set<String>()

    init(directory: URL) { self.directory = directory }

    func receive(_ path: String, size: UInt64, encrypted: Bool = false, read: ((Data) throws -> Void) throws -> Void) throws {
        guard seen.insert(path).inserted else {
            throw DataBackupError.unsupportedFormat
        }
        if path == "Manifest.json" || path == BackupZIP.credentialsPath {
            // Bound in-memory metadata independently of database and attachment size.
            guard size <= Self.metadataLimit, encrypted || path == "Manifest.json" else { throw DataBackupError.unsupportedFormat }
            var data = Data()
            try read { data.append($0) }
            if path == "Manifest.json" {
                manifest = data
            } else {
                credentials = try JSONDecoder().decode([DataBackupCredential].self, from: data)
            }
            return
        }
        if path.hasPrefix("Documents/") {
            let relative = String(path.dropFirst("Documents/".count))
            try DocumentImport.validate(relative)
            let document = StagedDocument()
            try writeFile(to: document.url, read: read)
            documents[relative] = document
            return
        }
        let imagePrefix = storeName + ".images/"
        if path.hasPrefix(imagePrefix) {
            let digest = path.dropFirst(imagePrefix.count).dropLast(".image".count)
            guard path.hasSuffix(".image"), digest.utf8.count == 64,
                  digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw DataBackupError.unsupportedFormat
            }
        } else if ![storeName, storeName + "-wal", storeName + "-shm"].contains(path) {
            throw DataBackupError.unsupportedFormat
        }
        let destination = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeFile(to: destination, read: read)
    }

    private func writeFile(to destination: URL, read: ((Data) throws -> Void) throws -> Void) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try read { try output.write(contentsOf: $0) }
    }

    func recover() throws -> DataBackupReadResult {
        struct Manifest: Decodable { let formatVersion: String }
        guard let manifest, try JSONDecoder().decode(Manifest.self, from: manifest).formatVersion == StartupPersistentStore.versionString,
              seen.contains(storeName) else { throw DataBackupError.unsupportedFormat }
        var result = try AppDataBackup.recover(from: directory.appendingPathComponent(storeName),
            credentials: credentials ?? [], allowSourceSidecarCreation: true)
        result.documents = documents
        return result
    }
}
