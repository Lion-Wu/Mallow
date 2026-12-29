import XCTest
import SwiftData
import SQLite3
import CoreData
@testable import Mallow

@MainActor
final class StartupDataRecoveryTests: XCTestCase {
    func testDevelopmentSchemaIsRejectedWithoutMigration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("development.store")
        let currentModel = try XCTUnwrap(NSManagedObjectModel.makeManagedObjectModel(for: [
            ChatSession.self, ChatMessage.self, AppSettings.self, ChatServerPreset.self,
            VoiceServerPreset.self, VoicePreset.self, SystemPromptPreset.self
        ]))
        let model = try XCTUnwrap(currentModel.copy() as? NSManagedObjectModel)
        let developmentField = NSAttributeDescription()
        developmentField.name = "developmentTokenCount"
        developmentField.attributeType = .integer64AttributeType
        developmentField.isOptional = true
        let entity = try XCTUnwrap(model.entitiesByName["ChatMessage"])
        entity.properties.append(developmentField)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(type: .sqlite, at: url)
        try coordinator.remove(store)
        let original = try Data(contentsOf: url)

        let operations: [() throws -> Void] = [
            { _ = try StartupPersistentStore.open(at: url) },
            { _ = try RecoveryStoreReader(url: url, allowSidecarCreation: true) }
        ]
        for operation in operations {
            XCTAssertThrowsError(try operation()) { error in
                XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
                XCTAssertEqual((error as NSError).code, NSPersistentStoreIncompatibleVersionHashError)
            }
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testCurrentStoreReopensWithItsGenerationRecords() throws {
        try withFixture { fixture in
            let container = try StartupPersistentStore.open(at: fixture.source)
            let messages = try ModelContext(container).fetch(FetchDescriptor<ChatMessage>())
            XCTAssertEqual(messages.count, 3)
            XCTAssertEqual(messages.first { !$0.isUser }?.generationRounds.first?.outputTokens, 12)
        }
    }

    func testHealthyStoreRoundTripsEveryEntityAndAcceptsNewWrites() throws {
        try withFixture { fixture in
            let attachment = XCTAttachment(contentsOfFile: fixture.source)
            attachment.name = "healthy-recovery-fixture.store"
            attachment.lifetime = .keepAlways
            add(attachment)
            let plan = try fixture.prepare()
            XCTAssertEqual(plan.categories.count, 7)
            XCTAssertTrue(plan.categories.allSatisfy { $0.recovered > 0 && $0.skipped == 0 && !$0.hasUnknownLoss && !$0.hasPartialLoss })
            try inspect(plan) { context in
                let messages = try context.fetch(FetchDescriptor<ChatMessage>())
                XCTAssertEqual(messages.count, 3)
                let answer = try XCTUnwrap(messages.first { !$0.isUser })
                XCTAssertEqual(answer.assistantText, "Readable answer")
                XCTAssertEqual(answer.generationRounds.first?.outputTokens, 12)
                XCTAssertEqual(try XCTUnwrap(answer.imageAttachments.first).loadData(), Fixture.image)
                XCTAssertEqual(answer.toolActivityPlacements.first?.activity.title, "Readable tool")
                XCTAssertEqual(answer.parentMessage?.content, "First question")
                XCTAssertEqual(try context.fetch(FetchDescriptor<VoicePreset>()).first?.promptText, "Voice reference")
                XCTAssertEqual(try context.fetch(FetchDescriptor<VoiceServerPreset>()).first?.serverAddress, "https://voice.example.test")
                XCTAssertEqual(try context.fetch(FetchDescriptor<ChatServerPreset>()).first?.selectedModel, "fixture-model")
                let settings = try XCTUnwrap(context.fetch(FetchDescriptor<AppSettings>()).first)
                XCTAssertEqual(settings.selectedModel, "fixture-model")
                XCTAssertEqual(ChatModelCapabilityStore.restoringPreferences(from: settings).thinkingPreferences["https://chat.example.test|fixture-model"], .high)
                settings.selectedModel = "updated-after-recovery"
                let message = ChatMessage(content: "New message after recovery", isUser: true, session: answer.session)
                context.insert(message)
                try context.save()
            }
            try inspect(plan) { context in
                XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatMessage>()), 4)
                XCTAssertEqual(try context.fetch(FetchDescriptor<AppSettings>()).first?.selectedModel, "updated-after-recovery")
            }
        }
    }

    func testBrokenRelationshipsAreSkippedWithoutCreatingChatsOrReparenting() throws {
        try withFixture { fixture in
            try fixture.sql("UPDATE ZCHATMESSAGE SET ZSESSION=999999 WHERE ZISUSER=1 AND ZPARENTMESSAGE IS NOT NULL")
            try fixture.sql("UPDATE ZCHATMESSAGE SET ZPARENTMESSAGE=Z_PK WHERE ZISUSER=0")
            let plan = try fixture.prepare()
            try inspect(plan) { context in
                let sessions = try context.fetch(FetchDescriptor<ChatSession>())
                XCTAssertEqual(sessions.count, 1)
                XCTAssertEqual(sessions.first?.messages.map(\.content), ["First question"])
            }
            XCTAssertEqual(try category("ChatMessage", in: plan).recovered, 1)
            XCTAssertEqual(try category("ChatMessage", in: plan).skipped, 2)
        }
    }

    func testRawExportPreservesUnreadableBytesAndSidecarsWithoutKeychain() throws {
        try withFixture { fixture in
            let source = fixture.root.appendingPathComponent("raw", isDirectory: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            let imageDirectory = source.appendingPathComponent("broken.store.images", isDirectory: true)
            try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
            let files = [
                "broken.store": Data([0, 255, 1]),
                "broken.store-wal": Data([7, 8]),
                "broken.store-shm": Data([9]),
                "broken.store.images/" + String(repeating: "a", count: 64) + ".image": Data([10, 255, 11])
            ]
            for (name, bytes) in files { try bytes.write(to: source.appendingPathComponent(name)) }
            let crashReports = source.appendingPathComponent("CrashReporter")
            try FileManager.default.createDirectory(at: crashReports, withIntermediateDirectories: true)
            try Data("unrelated report".utf8).write(to: crashReports.appendingPathComponent("report.plist"))
            let sources = StartupPersistentStore.exportSources(defaultStoreURL: source.appendingPathComponent("broken.store"))
            XCTAssertEqual(Set(sources.keys), Set([
                "Stores/broken.store", "Stores/broken.store-wal", "Stores/broken.store-shm", "Stores/broken.store.images"
            ]))
            let archive = try RawDataExport.prepare(sources: sources, temporaryDirectory: fixture.root)
            XCTAssertGreaterThan(try Data(contentsOf: archive.url).count, 0)
            #if os(macOS)
            let unpacked = fixture.root.appendingPathComponent("unpacked")
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", archive.url.path, unpacked.path]
            try unzip.run()
            unzip.waitUntilExit()
            XCTAssertEqual(unzip.terminationStatus, 0)
            let contents = unpacked.appendingPathComponent("Mallow Data")
            let expected = Dictionary(uniqueKeysWithValues: files.map { ("Stores/" + $0.key, $0.value) })
            for (name, bytes) in expected { XCTAssertEqual(try Data(contentsOf: contents.appendingPathComponent(name)), bytes) }
            let entries = try XCTUnwrap(FileManager.default.enumerator(atPath: unpacked.path)?.allObjects as? [String])
            let names = try entries.filter {
                try unpacked.appendingPathComponent($0).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            }
            let expectedNames = Set(expected.keys.map { "Mallow Data/" + $0 }).union(["Mallow Data/Manifest.json"])
            XCTAssertEqual(Set(names), expectedNames)
            #endif
            let attachment = XCTAttachment(contentsOfFile: archive.url)
            attachment.name = "raw-export-validation.zip"
            attachment.lifetime = .keepAlways
            add(attachment)
            for (name, bytes) in files { XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent(name)), bytes) }
            archive.discard()
            XCTAssertFalse(FileManager.default.fileExists(atPath: archive.url.deletingLastPathComponent().path))
        }
    }

    @concurrent nonisolated func testBackupReadsOnlySelectedKeychainItems() async throws {
        let service = "ExportValidation-" + UUID().uuidString
        let first = DataBackupCredential(presetID: UUID(), value: "synthetic-secret-1")
        let second = DataBackupCredential(presetID: UUID(), value: "synthetic-secret-2")
        defer {
            for key in [first, second] {
                let account = ChatAPIKeyStore.account(forChatServerPresetID: key.presetID)
                XCTAssertNoThrow(try KeychainStore.delete(service: service, account: account).get())
            }
        }
        XCTAssertEqual(try DataBackupCredentials.read(presetIDs: [first.presetID], service: service), [])
        for key in [first, second] {
            let account = ChatAPIKeyStore.account(forChatServerPresetID: key.presetID)
            try KeychainStore.saveString(key.value, service: service, account: account).get()
        }
        XCTAssertEqual(try DataBackupCredentials.read(presetIDs: [first.presetID], service: service), [first])
    }

    func testBackupPasswordMinimumCountsCharacters() {
        XCTAssertFalse(BackupZIP.validPassword("1234567"))
        XCTAssertFalse(BackupZIP.validPassword(" 1234567 "))
        XCTAssertFalse(BackupZIP.validPassword(String(repeating: "🙂", count: 7)))
        XCTAssertTrue(BackupZIP.validPassword("12345678"))
        XCTAssertTrue(BackupZIP.validPassword(String(repeating: "猫", count: 8)))
    }

    func testEncryptedBackupRoundTripAndCredentialIsolation() throws {
        try withFixture { fixture in
            let store = StartupPersistentStore.defaultURL.lastPathComponent
            let sources = ["Stores/" + store: fixture.source, "Stores/" + store + ".images": ChatImageStore.directory(for: fixture.source)]
            let plain = try RawDataExport.prepare(sources: sources, temporaryDirectory: fixture.root)
            defer { plain.discard() }
            XCTAssertEqual(plain.url.pathExtension, "zip")
            let unprotected = try DataBackupArchive.read(plain.url)
            XCTAssertTrue(unprotected.snapshot.credentials.isEmpty)
            let id = try XCTUnwrap(unprotected.snapshot.chatServers.first?.id)
            let secret = UUID().uuidString
            let password = "38479261"
            let keys = [DataBackupCredential(presetID: id, value: secret)]
            let staged = try RawDataExport.stage(sources: sources, credentials: keys, temporaryDirectory: fixture.root)
            let contents = staged.directory.appendingPathComponent(staged.contentsName)
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: contents.path)), ["Stores", "Manifest.json"])
            XCTAssertThrowsError(try BackupContents(directory: contents).receive("Credentials.json", size: 2) { _ in
                XCTFail("The unencrypted reader must reject credentials before reading their contents.")
            })
            let encrypted = try staged.archive(password: password)
            defer { encrypted.discard() }
            XCTAssertEqual(encrypted.url.pathExtension, "zip")
            XCTAssertThrowsError(try DataBackupArchive.read(encrypted.url)) { error in
                XCTAssertTrue(error is DataBackupArchive.PasswordRequired)
            }
            let bytes = try Data(contentsOf: encrypted.url)
            XCTAssertTrue(bytes.starts(with: [0x50, 0x4b, 0x03, 0x04]))
            // WinZip AES extra field, vendor "AE", strength 3 (AES-256), deflate.
            XCTAssertNotNil(bytes.range(of: Data([0x41, 0x45, 0x03, 0x08, 0x00])))
            XCTAssertNil(bytes.range(of: Data(secret.utf8)))
            XCTAssertNil(bytes.range(of: Data(password.utf8)))
            for wrong in ["short", "38479262"] {
                XCTAssertThrowsError(try DataBackupArchive.read(encrypted.url, password: wrong)) { error in
                    guard case DataBackupError.invalidEncryptedBackup = error else {
                        return XCTFail("Expected a password prompt, received \(error)")
                    }
                }
            }
            let restored = try DataBackupArchive.read(encrypted.url, password: password)
            XCTAssertEqual(restored.snapshot.credentials, keys)
            XCTAssertEqual(restored.snapshot.messages.count, unprotected.snapshot.messages.count)
            XCTAssertEqual(restored.snapshot.messages.count, 3)
            let unchanged = try DataBackupMerge.preview(current: restored, incoming: unprotected)
            XCTAssertEqual(unchanged.merged.credentials, restored.snapshot.credentials)
            var incoming = unprotected.snapshot
            incoming.chatServers[0].apiURL = "https://different.example.test"
            let moved = try DataBackupMerge.preview(current: restored, incoming: DataBackupReadResult(
                snapshot: incoming, categories: [], sourceRevision: unprotected.sourceRevision))
            XCTAssertTrue(moved.merged.credentials.isEmpty)
            XCTAssertEqual(moved.removedCredentialIDs, [id])
            // Change only the last byte of the first entry's AES authentication code.
            // The ZIP data descriptor follows it, leaving the compressed contents intact.
            var damaged = bytes
            let descriptor = try XCTUnwrap(bytes.range(of: Data([0x50, 0x4b, 0x07, 0x08])))
            damaged[descriptor.lowerBound - 1] ^= 1
            try damaged.write(to: encrypted.url)
            XCTAssertThrowsError(try DataBackupArchive.read(encrypted.url, password: password)) { error in
                guard case DataBackupError.invalidEncryptedBackup = error else {
                    return XCTFail("Expected authentication failure, received \(error)")
                }
            }
            try bytes.dropLast().write(to: encrypted.url)
            XCTAssertThrowsError(try DataBackupArchive.read(encrypted.url, password: password))
        }
    }

    func testDocumentMergePreservesConflictsAndSkipsRepeatedImports() throws {
        try withFixture { fixture in
            let manager = FileManager.default
            let source = fixture.root.appendingPathComponent("Incoming")
            let live = fixture.root.appendingPathComponent("Local")
            for folder in [source, live] {
                try manager.createDirectory(at: folder.appendingPathComponent("Notes"), withIntermediateDirectories: true)
                try Data("same".utf8).write(to: folder.appendingPathComponent("same.txt"))
            }
            let path = "Notes/Report.pdf"
            let copy = "Notes/Report (2).pdf"
            try Data("local".utf8).write(to: live.appendingPathComponent(path))
            try Data("other".utf8).write(to: source.appendingPathComponent(path))
            try Data("new".utf8).write(to: source.appendingPathComponent("Notes/new.txt"))
            let store = "Stores/" + StartupPersistentStore.defaultURL.lastPathComponent
            let sources = [store: fixture.source, store + ".images": ChatImageStore.directory(for: fixture.source), "Documents": source]
            let plain = try RawDataExport.prepare(sources: sources, temporaryDirectory: fixture.root)
            defer { plain.discard() }
            let incoming = try DataBackupArchive.read(plain.url)
            let current = try AppDataBackup.recover(from: fixture.source, allowSourceSidecarCreation: true)
            let preview = try DataBackupMerge.preview(current: current, incoming: incoming, documentsDirectory: live)
            XCTAssertEqual(Set(preview.documents.map(\.destination)), [copy, "Notes/new.txt"])
            for item in preview.documents { try item.install(from: incoming.documents, in: live) }
            XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(path)), Data("local".utf8))
            XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(copy)), Data("other".utf8))

            let staged = try RawDataExport.stage(sources: sources, credentials: [], temporaryDirectory: fixture.root)
            let password = String(repeating: "密钥🔐", count: 16)
            let encrypted = try staged.archive(password: password)
            defer { encrypted.discard() }
            let again = try DataBackupArchive.read(encrypted.url, password: password)
            XCTAssertEqual(again.documents.count, 3)
            let repeated = try DataBackupMerge.preview(current: current, incoming: again, documentsDirectory: live)
            XCTAssertTrue(repeated.documents.isEmpty)
            XCTAssertEqual(repeated.merged.messages.count, current.snapshot.messages.count)

            // A file replaced by the user after installation must survive rollback.
            try Data("changed".utf8).write(to: live.appendingPathComponent("Notes/new.txt"), options: .atomic)
            let journal = try JSONEncoder().encode(preview.documents)
            for item in try JSONDecoder().decode([DocumentImport].self, from: journal) { try item.rollback(in: live) }
            XCTAssertFalse(manager.fileExists(atPath: live.appendingPathComponent(copy).path))
            XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent("Notes/new.txt")), Data("changed".utf8))
            XCTAssertEqual(try Data(contentsOf: live.appendingPathComponent(path)), Data("local".utf8))
        }
    }

    func testDocumentImportRejectsUnsafePathsAndDoesNotOverwriteLateChanges() throws {
        try withFixture { fixture in
            let root = fixture.root.appendingPathComponent("Local")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let doc = StagedDocument()
            try Data("incoming".utf8).write(to: doc.url)
            XCTAssertThrowsError(try DocumentImport.plan(["../outside": doc], in: root))
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: fixture.root)
            XCTAssertThrowsError(try DocumentImport.plan(["link/outside": doc], in: root))
            let files = ["file": doc]
            let addition = try XCTUnwrap(DocumentImport.plan(files, in: root).first)
            let target = root.appendingPathComponent("file")
            try Data("local".utf8).write(to: target)
            XCTAssertThrowsError(try addition.install(from: files, in: root))
            try addition.rollback(in: root)
            XCTAssertEqual(try Data(contentsOf: target), Data("local".utf8))
        }
    }

    func testResetRemovesStoreWithoutReadingIt() throws {
        try withFixture { fixture in
            let manager = FileManager.default
            for suffix in ["-wal", "-shm"] {
                try Data([0, 255]).write(to: URL(fileURLWithPath: fixture.source.path + suffix))
            }
            let unrelated = fixture.root.appendingPathComponent("unrelated.txt")
            try Data("keep".utf8).write(to: unrelated)

            try StartupPersistentStore.reset(defaultStoreURL: fixture.source)

            XCTAssertFalse(manager.fileExists(atPath: fixture.source.path))
            for suffix in ["-wal", "-shm", ".images"] {
                XCTAssertFalse(manager.fileExists(atPath: fixture.source.path + suffix))
            }
            XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
            let container = try StartupPersistentStore.open(at: fixture.source)
            let context = ModelContext(container)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatMessage>()), 0)
            context.insert(ChatSession(title: "After reset"))
            try context.save()
            try container.erase()
        }
    }

    func testCancelledPreviewDoesNotModifySourceAndCanBeRepeated() throws {
        try withFixture { fixture in
            try fixture.sql("UPDATE ZCHATMESSAGE SET ZSTREAMSTARTEDAT='bad' WHERE ZISUSER=0")
            let original = try Data(contentsOf: fixture.source)
            for _ in 0..<3 {
                let plan = try fixture.prepare()
                XCTAssertEqual(plan.recoveredCount, 10)
                XCTAssertTrue(try category("ChatMessage", in: plan).hasPartialLoss)
                plan.discard()
                XCTAssertFalse(FileManager.default.fileExists(atPath: plan.directory.path))
                XCTAssertEqual(try Data(contentsOf: fixture.source), original)
            }
        }
    }

    func testUnreadableDatabaseDoesNotOfferEmptyRecoveryAsUsableData() throws {
        try withFixture { fixture in
            let bytes = Data(repeating: 0x41, count: 4096)
            try bytes.write(to: fixture.source)
            XCTAssertThrowsError(try fixture.prepare())
            XCTAssertEqual(try Data(contentsOf: fixture.source), bytes)
        }
    }

    private func category(_ id: String, in plan: DataRecoveryPlan) throws -> DataRecoveryCategory {
        try XCTUnwrap(plan.categories.first { $0.id == id })
    }

    private func inspect(_ plan: DataRecoveryPlan, body: (ModelContext) throws -> Void) throws {
        try autoreleasepool {
            let context = ModelContext(plan.container)
            context.autosaveEnabled = false
            try body(context)
        }
    }

    private func withFixture(body: (Fixture) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecoveryTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = Fixture(root: root)
        defer {
            for plan in fixture.plans where FileManager.default.fileExists(atPath: plan.directory.path) { plan.discard() }
            do { try FileManager.default.removeItem(at: root) }
            catch { XCTFail("Fixture cleanup failed: \(error)") }
        }
        try fixture.populate()
        try body(fixture)
    }

    @MainActor
    private final class Fixture {
        let root: URL
        var plans: [DataRecoveryPlan] = []
        var source: URL { root.appendingPathComponent("source.store") }
        static let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aXioAAAAASUVORK5CYII=")!

        init(root: URL) { self.root = root }

        func prepare() throws -> DataRecoveryPlan {
            let plan = try StartupDataRecovery.prepare(sourceURL: source, temporaryDirectory: root)
            plans.append(plan)
            return plan
        }

        func populate() throws {
            let working = root.appendingPathComponent("working.store")
            let container = try StartupPersistentStore.open(at: working)
            defer {
                do { try container.erase() }
                catch { XCTFail("Fixture store cleanup failed: \(error)") }
            }
            try autoreleasepool {
                let context = ModelContext(container)
                context.autosaveEnabled = false
                let session = ChatSession(title: "Recovery validation chat")
                context.insert(session)
                let question = ChatMessage(content: "First question", isUser: true, session: session)
                context.insert(question)
                let answer = ChatMessage(
                    content: "Readable answer", assistantSegments: [ChatAssistantSegment(kind: .text, text: "Readable answer")],
                    imageAttachments: [ChatImageAttachment(mimeType: "image/png", data: Self.image)],
                    isUser: false, modelIdentifier: "fixture-model",
                    toolActivityPlacements: [ChatToolActivityPlacement(
                        activity: ChatToolActivity(id: "tool-1", toolName: "calendar", title: "Readable tool", phase: .succeeded),
                        scope: .body, offset: 0, assistantSegmentAnchor: ChatAssistantSegmentAnchor(segmentIndex: 0, characterOffset: 0)
                    )], session: session, parentMessage: question
                )
                answer.generationRounds = [ChatGenerationRound(
                    id: UUID(), requestStyle: .openAIResponses, requestedModel: "fixture-model",
                    requestURL: "https://chat.example.test/v1/responses", startedAt: Date(),
                    previousResponseID: nil, hasFinalUsage: true,
                    providerFields: ["usage": .object(["output_tokens": .number(12)])]
                )]
                context.insert(answer)
                let followup = ChatMessage(content: "Second question", isUser: true, session: session, parentMessage: answer)
                context.insert(followup)
                session.activeRootMessageID = question.id
                question.activeChildMessageID = answer.id
                answer.activeChildMessageID = followup.id
                let preset = SystemPromptPreset(name: "Recovery prompt", mode: "normal", normalPrompt: "Normal prompt", voicePrompt: "Voice prompt")
                context.insert(preset)
                let voicePrompt = SystemPromptPreset(name: "Voice prompt fixture", mode: "voice", voicePrompt: "Selected voice prompt")
                context.insert(voicePrompt)
                let settings = AppSettings(selectedModel: "fixture-model", selectedNormalSystemPromptPresetID: preset.id, selectedVoiceSystemPromptPresetID: voicePrompt.id)
                try ChatModelCapabilityStore(thinkingPreferences: ["https://chat.example.test|fixture-model": .high]).savePreferences(to: settings)
                context.insert(settings)
                context.insert(ChatServerPreset(name: "Chat fixture", apiURL: "https://chat.example.test", selectedModel: "fixture-model"))
                context.insert(VoiceServerPreset(name: "Voice server fixture", serverAddress: "https://voice.example.test"))
                context.insert(VoicePreset(name: "Voice fixture", promptText: "Voice reference"))
                try session.synchronizeTransientMessageStateForPersistence()
                try ChatImageStore.persistPending(in: context)
                try context.save()
            }
            // A read-only backup does not compete with Core Data's asynchronous
            // connection cleanup for the write lock required by VACUUM INTO.
            try database(at: working) { origin in
                var destination: OpaquePointer?
                guard sqlite3_open(source.path, &destination) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
                defer { sqlite3_close(destination) }
                guard let backup = sqlite3_backup_init(destination, "main", origin, "main") else { throw CocoaError(.fileReadUnknown) }
                let status = sqlite3_backup_step(backup, -1)
                let finish = sqlite3_backup_finish(backup)
                guard status == SQLITE_DONE, finish == SQLITE_OK,
                      sqlite3_exec(destination, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else {
                    throw CocoaError(.fileReadUnknown)
                }
            }
            try ChatImageStore.copy(from: working, to: source)
        }

        func sql(_ statement: String, at url: URL? = nil) throws {
            try database(at: url ?? source) { database in
                guard sqlite3_exec(database, statement, nil, nil, nil) == SQLITE_OK else {
                    throw NSError(domain: "FixtureSQLite", code: Int(sqlite3_errcode(database)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))])
                }
            }
        }

        private func database<T>(at url: URL, body: (OpaquePointer) throws -> T) throws -> T {
            var handle: OpaquePointer?
            let status = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil)
            defer { if let handle { sqlite3_close(handle) } }
            guard status == SQLITE_OK, let handle else { throw CocoaError(.fileReadUnknown) }
            return try body(handle)
        }
    }
}
