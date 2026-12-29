import Foundation
import Minizip

nonisolated enum BackupZIP {
    static let credentialsPath = "Credentials.json"
    private static let bufferSize = 256 * 1024

    static func validPassword(_ password: String) -> Bool {
        password.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8 && !password.utf8.contains(0)
    }

    private static func withArchive(_ url: URL, writing: Bool, _ body: (UnsafeMutableRawPointer) throws -> Void) throws {
        let failure = CocoaError(writing ? .fileWriteUnknown : .fileReadCorruptFile)
        var stream = mz_stream_os_create()
        var handle = mz_zip_create()
        defer {
            mz_zip_delete(&handle)
            mz_stream_os_delete(&stream)
        }
        guard let archive = handle, let file = stream else { throw failure }
        let mode = writing ? MZ_OPEN_MODE_WRITE | MZ_OPEN_MODE_CREATE : MZ_OPEN_MODE_READ
        if writing {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw failure
            }
        }
        guard mz_stream_os_open(file, url.path, mode | MZ_OPEN_MODE_NOFOLLOW) == MZ_OK else { throw failure }
        guard mz_zip_open(archive, file, mode) == MZ_OK else {
            mz_stream_os_close(file)
            throw DataBackupError.unsupportedFormat
        }
        let result = Result { try body(archive) }
        let zipStatus = mz_zip_close(archive)
        let fileStatus = mz_stream_os_close(file)
        try result.get()
        guard zipStatus == MZ_OK, fileStatus == MZ_OK else { throw failure }
    }

    static func write(contents: URL, credentials: [DataBackupCredential]?, to url: URL, password: String?) throws {
        guard (password == nil) == (credentials == nil) else { throw DataBackupError.unsupportedFormat }
        if let password, !validPassword(password) { throw DataBackupError.invalidEncryptedBackup }
        let password = password?.precomposedStringWithCanonicalMapping
        try withArchive(url, writing: true) { archive in
            func check(_ status: Int32) throws {
                guard status == MZ_OK else { throw CocoaError(.fileWriteUnknown) }
            }

            func begin(_ path: String, size: Int, directory: Bool = false, modified: Date? = nil) throws {
                var entry = mz_zip_file()
                entry.version_madeby = MinizipVersionMadeBy
                entry.flag = UInt16(MZ_ZIP_FLAG_UTF8)
                entry.modified_date = time_t((modified ?? Date()).timeIntervalSince1970)
                entry.external_fa = UInt32(directory ? S_IFDIR | 0o700 : S_IFREG | 0o600) << 16
                entry.compression_method = UInt16(MZ_COMPRESS_METHOD_DEFLATE)
                entry.uncompressed_size = Int64(size)
                if password != nil && !directory {
                    entry.aes_version = UInt16(MZ_AES_VERSION)
                    entry.aes_strength = UInt8(MZ_AES_STRENGTH_256)
                }
                try path.withCString {
                    entry.filename = $0
                    try check(mz_zip_entry_write_open(archive, &entry, Int16(MZ_COMPRESS_LEVEL_DEFAULT), 0, directory ? nil : password))
                }
            }

            func write(_ data: Data) throws {
                let count = data.withUnsafeBytes { mz_zip_entry_write(archive, $0.baseAddress, Int32($0.count)) }
                guard count == data.count else { throw CocoaError(.fileWriteUnknown) }
            }

            let root = contents.lastPathComponent + "/"
            // Check the password on a small entry before extracting a potentially large database.
            if let credentials {
                let keys = try JSONEncoder().encode(credentials)
                guard keys.count <= BackupContents.metadataLimit else { throw DataBackupError.unsupportedFormat }
                try begin(root + credentialsPath, size: keys.count)
                try write(keys)
                try check(mz_zip_entry_close(archive))
            }

            func append(_ directory: URL, prefix: String) throws {
                let properties: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(properties))
                if files.isEmpty {
                    try begin(prefix, size: 0, directory: true)
                    try check(mz_zip_entry_close(archive))
                }
                for file in files {
                    try Task.checkCancellation()
                    let info = try file.resourceValues(forKeys: properties)
                    guard info.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
                    let path = prefix + file.lastPathComponent
                    if info.isDirectory == true {
                        try append(file, prefix: path + "/")
                        continue
                    }
                    guard info.isRegularFile == true, let size = info.fileSize else { throw CocoaError(.fileReadUnknown) }
                    try begin(path, size: size, modified: info.contentModificationDate)
                    let input = try FileHandle(forReadingFrom: file)
                    defer { try? input.close() }
                    var remaining = size
                    while remaining > 0 {
                        try Task.checkCancellation()
                        guard let data = try input.read(upToCount: min(remaining, bufferSize)), !data.isEmpty else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        try write(data)
                        remaining -= data.count
                    }
                    try check(mz_zip_entry_close(archive))
                }
            }
            try append(contents, prefix: root)
        }
    }

    static func read(_ url: URL, password: String?, into contents: BackupContents) throws {
        if let password, !validPassword(password) { throw DataBackupError.invalidEncryptedBackup }
        let password = password?.precomposedStringWithCanonicalMapping
        let prefix = RawDataExport.contentsName + "/"
        var buffer = Data(count: bufferSize)
        var foundCredentials = false
        try withArchive(url, writing: false) { archive in
            func readEntry() throws {
                try Task.checkCancellation()
                var pointer: UnsafeMutablePointer<mz_zip_file>?
                guard mz_zip_entry_get_info(archive, &pointer) == MZ_OK, let entry = pointer?.pointee,
                      let name = entry.filename, let fullPath = String(validatingCString: name),
                      fullPath.utf8.count == entry.filename_size else { throw DataBackupError.unsupportedFormat }
                guard fullPath.hasPrefix(prefix), mz_zip_entry_is_dir(archive) != MZ_OK else { return }
                let size = entry.uncompressed_size
                let path = String(fullPath.dropFirst(prefix.count))
                let encrypted = entry.flag & UInt16(MZ_ZIP_FLAG_ENCRYPTED) != 0
                var mode: UInt32 = 0
                guard mz_zip_attrib_convert(UInt8(entry.version_madeby >> 8), entry.external_fa,
                                            UInt8(MZ_HOST_SYSTEM_UNIX), &mode) == MZ_OK,
                      mode & UInt32(S_IFMT) == 0 || mode & UInt32(S_IFMT) == S_IFREG,
                      size >= 0, entry.compressed_size >= 0,
                      encrypted == (entry.aes_version != 0),
                      !encrypted || entry.aes_strength == MZ_AES_STRENGTH_256 else { throw DataBackupError.unsupportedFormat }
                if encrypted && password == nil { throw DataBackupArchive.PasswordRequired() }
                guard size == 0 || encrypted == (password != nil) else { throw DataBackupError.unsupportedFormat }
                if path == credentialsPath { foundCredentials = true }
                try contents.receive(path, size: UInt64(size), encrypted: encrypted) { write in
                    let error: DataBackupError = encrypted ? .invalidEncryptedBackup : .integrityCheckFailed
                    guard mz_zip_entry_read_open(archive, 0, encrypted ? password : nil) == MZ_OK else { throw error }
                    var remaining = size
                    while true {
                        try Task.checkCancellation()
                        let count = buffer.withUnsafeMutableBytes { mz_zip_entry_read(archive, $0.baseAddress, Int32($0.count)) }
                        guard count >= 0, count <= remaining else { throw error }
                        if count == 0 { break }
                        try write(buffer.prefix(Int(count)))
                        remaining -= Int64(count)
                    }
                    // Finalization verifies the WinZip AES authentication code before metadata is decoded.
                    guard mz_zip_entry_close(archive) == MZ_OK, remaining == 0 else { throw error }
                }
            }
            var count: UInt64 = 0
            guard mz_zip_get_number_entry(archive, &count) == MZ_OK else { throw DataBackupError.unsupportedFormat }
            var status = mz_zip_goto_first_entry(archive)
            for _ in 0..<count {
                guard status == MZ_OK else { throw DataBackupError.unsupportedFormat }
                try readEntry()
                status = mz_zip_goto_next_entry(archive)
            }
            guard status == MZ_END_OF_LIST, foundCredentials == (password != nil) else {
                throw DataBackupError.unsupportedFormat
            }
        }
    }
}
