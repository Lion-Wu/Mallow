import Foundation

nonisolated protocol BackgroundDiscardable: Sendable {
    func discard()
}

nonisolated extension BackgroundDiscardable {
    func discardInBackground() {
        DispatchQueue.global(qos: .utility).async { discard() }
    }
}

nonisolated struct RawDataExport: BackgroundDiscardable {
    static let contentsName = "Mallow Data"

    let url: URL

    /// Copies owned data without opening or interpreting a possibly damaged store.
    static func prepare(
        sources: [String: URL],
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> RawDataExport {
        try stage(sources: sources, temporaryDirectory: temporaryDirectory).archive()
    }

    struct StagedSnapshot: BackgroundDiscardable {
        let directory: URL
        var contentsName: String = RawDataExport.contentsName

        // Credentials stay in memory until written to the encrypted ZIP.
        var credentials: [DataBackupCredential]?

        func archive(password: String? = nil) throws -> RawDataExport {
            let manager = FileManager.default
            var keepArchive = false
            defer { if !keepArchive { discard() } }
            try Task.checkCancellation()
            let contents = directory.appendingPathComponent(contentsName, isDirectory: true)
            let archive = directory.appendingPathComponent(contentsName + ".zip")
            try BackupZIP.write(contents: contents, credentials: credentials, to: archive, password: password)
            try manager.removeItem(at: contents)
            keepArchive = true
            return RawDataExport(url: archive)
        }

        func discard() { RawDataExport.remove(directory) }

        func append(sources: [String: URL]) throws {
            let manager = FileManager.default
            let contents = directory.appendingPathComponent(contentsName, isDirectory: true)
            for (name, source) in sources.sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                if manager.fileExists(atPath: source.path) {
                    let destination = contents.appendingPathComponent(name)
                    try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if source.pathExtension == "images" {
                        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                        // Atomic image writes can have temporary siblings. Copy only
                        // published images, whose lifetime is protected by the caller.
                        for file in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) where file.pathExtension == "image" {
                            try RawDataExport.copyStoredFiles(from: file, to: destination.appendingPathComponent(file.lastPathComponent))
                        }
                    } else {
                        try RawDataExport.copyStoredFiles(from: source, to: destination)
                    }
                }
            }
        }
    }

    static func prepareFiles(_ sources: [URL]) throws -> RawDataExport {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("DataExport-" + UUID().uuidString)
        let snapshot = StagedSnapshot(directory: directory, contentsName: "Unused Files")
        let contents = directory.appendingPathComponent(snapshot.contentsName, isDirectory: true)
        var complete = false
        defer { if !complete { snapshot.discard() } }
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)
        for source in sources {
            try Task.checkCancellation()
            try copyStoredFiles(from: source, to: contents.appendingPathComponent(source.lastPathComponent), skipSymbolicLinks: false)
        }
        let archive = try snapshot.archive()
        complete = true
        return archive
    }

    static func stage(
        sources: [String: URL], credentials: [DataBackupCredential]? = nil,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> StagedSnapshot {
        let manager = FileManager.default
        let directory = temporaryDirectory.appendingPathComponent("DataExport-" + UUID().uuidString)
        let contents = directory.appendingPathComponent(contentsName, isDirectory: true)
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)
        var keepArchive = false
        defer {
            if !keepArchive { remove(directory) }
        }
        for (name, source) in sources.sorted(by: { $0.key < $1.key }) {
            if manager.fileExists(atPath: source.path) {
                let destination = contents.appendingPathComponent(name)
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try copyStoredFiles(from: source, to: destination)
            }
        }
        let manifest: [String: Any] = [
            "formatVersion": StartupPersistentStore.versionString,
            "bundleIdentifier": Bundle.main.bundleIdentifier ?? "Mallow",
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: contents.appendingPathComponent("Manifest.json"))
        keepArchive = true
        return StagedSnapshot(directory: directory, credentials: credentials)
    }

    // Emergency exports must work even when the database or Keychain is unavailable.
    static func applicationSnapshot() throws -> RawDataExport {
        try stage(sources: applicationSources()).archive()
    }

    static func applicationSources() throws -> [String: URL] {
        // Never archive shared home directories from an unsigned, unsandboxed build.
        guard DataStorageInspector.hasPrivateContainer else {
            throw CocoaError(.fileReadNoPermission)
        }
        let manager = FileManager.default
        var sources = StartupPersistentStore.exportSources()
        sources["Documents"] = try manager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        return sources
    }

    func discard() { Self.remove(url.deletingLastPathComponent()) }

    private static func copyStoredFiles(from source: URL, to destination: URL, skipSymbolicLinks: Bool = true) throws {
        try Task.checkCancellation()
        let manager = FileManager.default
        let values = try source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        // Sandbox Library links point to system-managed locations outside the
        // app's stored data. Never follow them into the export.
        if values.isSymbolicLink == true {
            if skipSymbolicLinks { return }
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSURLErrorKey: source])
        }
        if values.isDirectory == true {
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
            for child in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) {
                try copyStoredFiles(from: child, to: destination.appendingPathComponent(child.lastPathComponent), skipSymbolicLinks: skipSymbolicLinks)
            }
        } else {
            try manager.copyItem(at: source, to: destination)
        }
    }

    private static func remove(_ directory: URL) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do { try FileManager.default.removeItem(at: directory) }
        catch { print("Could not remove data export: \(error)") }
    }
}
