import CryptoKit
import Foundation
import SwiftData

enum ChatImageAttachmentLimits {
    static let maximumAttachmentCount = 9
}

/// A small, portable image reference. Encoded records never contain image bytes.
struct ChatImageAttachment: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let mimeType: String
    let byteCount: Int
    let digest: String
    private var payload: Data?
    private var fileURL: URL?
    private var lease: ChatImageFileLease?

    private enum CodingKeys: String, CodingKey { case id, mimeType, byteCount, digest }

    init(id: UUID = UUID(), mimeType: String, data: Data) {
        self.id = id
        self.mimeType = mimeType
        byteCount = data.count
        digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        payload = data
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        mimeType = try values.decode(String.self, forKey: .mimeType)
        byteCount = try values.decode(Int.self, forKey: .byteCount)
        digest = try values.decode(String.self, forKey: .digest)
        guard byteCount > 0, mimeType.hasPrefix("image/"),
              digest.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid image reference."))
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.mimeType == rhs.mimeType && lhs.byteCount == rhs.byteCount && lhs.digest == rhs.digest
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id); hasher.combine(mimeType); hasher.combine(byteCount); hasher.combine(digest)
    }

    func loadData() throws -> Data {
        if let payload { return payload }
        guard let fileURL else { throw CocoaError(.fileNoSuchFile) }
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        guard data.count == byteCount,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    func materialized() throws -> Self {
        var copy = self
        copy.payload = try loadData()
        copy.fileURL = nil
        copy.lease = nil
        return copy
    }

    func resolved(at storeURL: URL) -> Self {
        var copy = self
        copy.fileURL = ChatImageStore.directory(for: storeURL).appendingPathComponent(digest + ".image")
        if let fileURL = copy.fileURL { copy.lease = ChatImageFileLease(fileURL) }
        return copy
    }

    func persisted(at storeURL: URL, staging: Bool = false) throws -> Self {
        var copy = resolved(at: storeURL)
        guard let destination = copy.fileURL else { throw CocoaError(.fileWriteUnknown) }
        let existed = FileManager.default.fileExists(atPath: destination.path)
        if !staging { ChatImageFileLease.registry.preserve(destination) }
        if fileURL != destination || payload != nil {
            let bytes = try loadData()
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Immutable content names make copying before the database commit safe.
            // Replacing identical bytes also repairs an explicitly imported damaged file.
            try bytes.write(to: destination, options: .atomic)
        }
        copy.payload = nil
        if staging, !existed { try ChatImageFileLease.registry.removeWhenUnused(destination) }
        return copy
    }

    static func encodeList(_ attachments: [Self]) -> Data? {
        guard !attachments.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(attachments)
    }

    static func decodeList(from data: Data?, storeURL: URL? = nil) -> [Self] {
        guard let data else { return [] }
        let values = (try? JSONDecoder().decode([Self].self, from: data)) ?? []
        return storeURL.map { url in values.map { $0.resolved(at: url) } } ?? values
    }
}

/// The database and its adjacent image directory form one portable store.
/// Only metadata is read during list rendering and branch capability checks.
nonisolated enum ChatImageStore {
    static func directory(for storeURL: URL) -> URL { storeURL.appendingPathExtension("images") }

    struct ReadLease: Sendable {
        fileprivate let lease: ChatImageFileLease
    }

    /// Keep files referenced by a fixed database snapshot alive while they are copied.
    static func retainFiles(at storeURL: URL) -> ReadLease {
        ReadLease(lease: ChatImageFileLease(URL(fileURLWithPath: directory(for: storeURL).path, isDirectory: true)))
    }

    static func withWriteTransaction<T>(for context: ModelContext, _ body: () throws -> T) rethrows -> T {
        guard let configuration = context.container.configurations.first,
              !configuration.isStoredInMemoryOnly else {
            return try body()
        }
        return try withWriteTransaction(at: configuration.url, body)
    }

    static func withWriteTransaction<T>(at storeURL: URL, _ body: () throws -> T) rethrows -> T {
        let dir = URL(fileURLWithPath: directory(for: storeURL).path, isDirectory: true)
        ChatImageFileLease.registry.beginWriteTransaction(in: dir)
        defer { ChatImageFileLease.registry.endWriteTransaction(in: dir) }
        return try body()
    }

    static func persistPending(in context: ModelContext) throws {
        for case let message as ChatMessage in context.insertedModelsArray + context.changedModelsArray {
            try message.persistImages()
        }
    }

    static func removeUnreferencedFiles(at storeURL: URL) throws {
        let root = directory(for: storeURL)
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let names = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "image" }.map { $0.deletingPathExtension().lastPathComponent }
        try removeUnreferenced(Set(names), at: storeURL)
    }

    static func copy(from source: URL, to destination: URL) throws {
        let sourceDirectory = directory(for: source)
        let manager = FileManager.default
        guard manager.fileExists(atPath: sourceDirectory.path) else { return }
        let destinationDirectory = directory(for: destination)
        try manager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        for file in try manager.contentsOfDirectory(at: sourceDirectory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) {
            let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true,
                  file.pathExtension == "image" else { throw CocoaError(.fileReadCorruptFile) }
            let target = destinationDirectory.appendingPathComponent(file.lastPathComponent)
            ChatImageFileLease.registry.preserve(target)
            // Only skip rewriting an existing target when its bytes cryptographically
            // match the content-addressed digest; otherwise overwrite to repair damaged files.
            let expectedDigest = file.deletingPathExtension().lastPathComponent
            if manager.fileExists(atPath: target.path),
               let targetValues = try? target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
               targetValues.isRegularFile == true,
               targetValues.isSymbolicLink != true,
               let sourceSize = properties.fileSize,
               targetValues.fileSize == sourceSize,
               let existingBytes = try? Data(contentsOf: target, options: .mappedIfSafe),
               existingBytes.count == sourceSize,
               SHA256.hash(data: existingBytes).map({ String(format: "%02x", $0) }).joined() == expectedDigest {
                continue
            }
            try Data(contentsOf: file, options: .mappedIfSafe).write(to: target, options: .atomic)
        }
    }

    /// Called only after a committed deletion, with the removed records' file names.
    /// Other images (including pending work) are never swept as a side effect.
    static func removeUnreferenced(_ digests: Set<String>, at storeURL: URL) throws {
        guard !digests.isEmpty else { return }
        let dir = URL(fileURLWithPath: directory(for: storeURL).path, isDirectory: true)
        // Snapshot the write/preserve generation before reading SQLite. If any write
        // transaction is active or starts/commits concurrently, deletion is skipped
        // so a newly re-sent or imported attachment can never be removed from a stale read.
        guard let snapshotGeneration = ChatImageFileLease.registry.beginSweep(in: dir) else {
            return
        }
        var candidates = digests
        let reader = try RecoveryStoreReader(url: storeURL, allowSidecarCreation: true)
        try reader.query("SELECT ZIMAGEATTACHMENTREFERENCESDATA FROM ZCHATMESSAGE WHERE ZIMAGEATTACHMENTREFERENCESDATA IS NOT NULL") { row in
            let data: Data = try row.value("imageAttachmentReferencesData")
            let references = try JSONDecoder().decode([ChatImageAttachment].self, from: data)
            candidates.subtract(references.map(\.digest))
        }
        for digest in candidates {
            let file = directory(for: storeURL).appendingPathComponent(digest + ".image")
            try ChatImageFileLease.registry.removeWhenUnused(file, ifUnmodifiedSince: snapshotGeneration)
        }
    }
}

/// Active drafts, previews, and request snapshots keep their files alive after a
/// message is deleted. Committed references are checked separately by the store.
fileprivate final class ChatImageFileLease: @unchecked Sendable {
    static let registry = Registry()
    let url: URL
    init(_ url: URL) { self.url = url; Self.registry.retain(url) }
    deinit { Self.registry.release(url) }

    final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [URL: Int] = [:]
        private var pendingRemoval = Set<URL>()
        private var generation: UInt64 = 0
        private var activeWriteTransactions: [URL: Int] = [:]
        private var directoryGenerations: [URL: UInt64] = [:]

        private func normalized(_ url: URL) -> URL {
            if url.hasDirectoryPath {
                return URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
            }
            return url.standardizedFileURL
        }

        private func directoryKey(for fileURL: URL) -> URL {
            URL(fileURLWithPath: fileURL.standardizedFileURL.deletingLastPathComponent().path, isDirectory: true)
        }

        func beginWriteTransaction(in directory: URL) {
            let key = normalized(directory)
            lock.lock(); defer { lock.unlock() }
            activeWriteTransactions[key, default: 0] += 1
            generation &+= 1
            directoryGenerations[key] = generation
        }

        func endWriteTransaction(in directory: URL) {
            let key = normalized(directory)
            lock.lock(); defer { lock.unlock() }
            let remaining = max(0, activeWriteTransactions[key, default: 1] - 1)
            if remaining == 0 {
                activeWriteTransactions.removeValue(forKey: key)
            } else {
                activeWriteTransactions[key] = remaining
            }
            generation &+= 1
            directoryGenerations[key] = generation
        }

        func beginSweep(in directory: URL) -> UInt64? {
            let key = normalized(directory)
            lock.lock(); defer { lock.unlock() }
            guard activeWriteTransactions[key, default: 0] == 0 else { return nil }
            return generation
        }

        func retain(_ url: URL) {
            let key = normalized(url)
            lock.lock(); defer { lock.unlock() }
            counts[key, default: 0] += 1
        }

        func preserve(_ url: URL) {
            let key = normalized(url)
            lock.lock(); defer { lock.unlock() }
            generation &+= 1
            directoryGenerations[directoryKey(for: key)] = generation
            pendingRemoval.remove(key)
        }

        func removeWhenUnused(_ url: URL, ifUnmodifiedSince snapshotGeneration: UInt64? = nil) throws {
            let key = normalized(url)
            let dirKey = directoryKey(for: key)
            lock.lock(); defer { lock.unlock() }
            if let snapshotGeneration {
                if activeWriteTransactions[dirKey, default: 0] > 0 { return }
                if let dirGen = directoryGenerations[dirKey], dirGen > snapshotGeneration { return }
            }
            if isRetained(key) { pendingRemoval.insert(key); return }
            if FileManager.default.fileExists(atPath: key.path) { try FileManager.default.removeItem(at: key) }
        }

        func release(_ url: URL) {
            let key = normalized(url)
            lock.lock()
            let count = counts[key, default: 1] - 1
            if count > 0 { counts[key] = count; lock.unlock(); return }
            counts.removeValue(forKey: key)
            let candidates: [URL] = key.hasDirectoryPath
                ? pendingRemoval.filter { directoryKey(for: $0) == key }
                : (pendingRemoval.contains(key) ? [key] : [])
            lock.unlock()
            guard !candidates.isEmpty else { return }
            DispatchQueue.global(qos: .utility).async {
                for candidate in candidates { self.removePendingFile(candidate) }
            }
        }

        private func isRetained(_ key: URL) -> Bool {
            counts[key, default: 0] > 0 || counts[directoryKey(for: key), default: 0] > 0
        }

        private func removePendingFile(_ key: URL) {
            let dirKey = directoryKey(for: key)
            lock.lock(); defer { lock.unlock() }
            guard activeWriteTransactions[dirKey, default: 0] == 0,
                  !isRetained(key),
                  pendingRemoval.remove(key) != nil else { return }
            do {
                if FileManager.default.fileExists(atPath: key.path) { try FileManager.default.removeItem(at: key) }
            } catch { print("Could not remove unused image: \(error)") }
        }
    }
}
