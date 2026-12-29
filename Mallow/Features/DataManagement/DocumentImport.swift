import Foundation
import Darwin

/// Archive names are never used as paths in the staging area.
nonisolated final class StagedDocument: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("DataImport-" + UUID().uuidString)

    deinit {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        catch { print("Could not discard staged document: \(error)") }
    }
}

nonisolated struct DocumentImport: Codable, Equatable, Sendable {
    let source: String
    let destination: String
    private let inode: UInt64

    static func directory() throws -> URL {
        guard DataStorageInspector.hasPrivateContainer else { throw CocoaError(.fileWriteNoPermission) }
        return try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
    }

    static func validate(_ path: String) throws {
        guard !path.contains("\\"), !path.contains("\0"),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { throw DataBackupError.unsupportedFormat }
    }

    private static func info(_ url: URL) throws -> stat? {
        var value = stat()
        if lstat(url.path, &value) == 0 { return value }
        if errno == ENOENT { return nil }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    // Check every existing ancestor, including dangling links, before reading or publishing files.
    private static func resolve(_ path: String, in root: URL) throws -> URL {
        try validate(path)
        var url = root
        for part in path.split(separator: "/") {
            if let parent = try info(url), parent.st_mode & S_IFMT != S_IFDIR {
                throw CocoaError(.fileWriteNoPermission)
            }
            url.appendPathComponent(String(part), isDirectory: false)
        }
        return url
    }

    static func plan(_ files: [String: StagedDocument], in directory: URL? = nil) throws -> [Self] {
        guard !files.isEmpty else { return [] }
        let root = try directory ?? Self.directory()
        let manager = FileManager.default
        var additions: [Self] = []
        var reserved = Set(files.keys.map { $0.lowercased() })
        for (source, document) in files.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            let target = try resolve(source, in: root)
            guard let staged = try info(document.url) else { throw CocoaError(.fileReadNoSuchFile) }
            func identical(_ candidate: URL) throws -> Bool {
                guard let existing = try info(candidate), existing.st_mode & S_IFMT == S_IFREG,
                      existing.st_size == staged.st_size else { return false }
                return manager.contentsEqual(atPath: document.url.path, andPath: candidate.path)
            }
            var destination = source
            if try info(target) != nil {
                if try identical(target) { continue }
                let parent = target.deletingLastPathComponent()
                let prefix = target.deletingPathExtension().lastPathComponent + " ("
                let suffix = target.pathExtension.isEmpty ? ")" : ")." + target.pathExtension
                // Look beyond numbering gaps so deleting an older copy doesn't create duplicates.
                let names = try manager.contentsOfDirectory(atPath: parent.path)
                let duplicate = try names.contains { name in
                    guard name.hasPrefix(prefix), name.hasSuffix(suffix),
                          let number = Int(name.dropFirst(prefix.count).dropLast(suffix.count)), number >= 2 else { return false }
                    return try identical(parent.appendingPathComponent(name))
                }
                if duplicate { continue }
                let folder = source.dropLast(target.lastPathComponent.count)
                var number = 2
                repeat {
                    destination = folder + prefix + String(number) + suffix
                    number += 1
                } while try reserved.contains(destination.lowercased()) || info(root.appendingPathComponent(destination)) != nil
                reserved.insert(destination.lowercased())
            }
            additions.append(Self(source: source, destination: destination, inode: staged.st_ino))
        }
        return additions
    }

    func install(from files: [String: StagedDocument], in root: URL) throws {
        let target = try Self.resolve(destination, in: root)
        guard let file = files[source], try Self.info(file.url)?.st_ino == inode else { throw DataBackupError.dataChanged }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A hard link publishes the complete staged file atomically and never replaces an existing path.
        try FileManager.default.linkItem(at: file.url, to: target)
    }

    func rollback(in root: URL) throws {
        let target = try Self.resolve(destination, in: root)
        guard let existing = try Self.info(target), existing.st_mode & S_IFMT == S_IFREG, existing.st_ino == inode else { return }
        try FileManager.default.removeItem(at: target)
    }
}
