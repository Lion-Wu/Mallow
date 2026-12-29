import Foundation
import Combine
import CryptoKit
import SwiftData

@MainActor
final class DataManagementModel: ObservableObject {
    enum OperationKind {
        case loadUsage, loadCatalog, exportBackup, exportUnusedFiles, readImport, mergeImport
        case cleanNetworkCache, cleanTemporaryFiles, scanData, deleteUnusedFiles
        case deleteChats, deleteAttachments, deletePreference, deleteModelData, deleteIssues, recoverMessages
    }

    struct OperationProgress {
        let kind: OperationKind
        var message: String
    }

    @Published private(set) var usage: DataStorageUsage?
    @Published private(set) var progress: OperationProgress?
    var isBusy: Bool { progress != nil }
    @Published var errorMessage: String?
    @Published var passwordPrompt: BackupPasswordPrompt?
    @Published private(set) var passwordRejected = false
    @Published private(set) var preparedExport: DataPreparedExport?
    @Published var preview: DataImportPreview? {
        didSet { if preview == nil { updateStoredDataIfNeeded() } }
    }
    @Published private(set) var catalog: DataStorageCatalog?
    @Published private(set) var cleanupReport: DataCleanupReport?
    @Published private(set) var unusedFiles: [DataUnusedFile]?
    @Published private(set) var attachmentThumbnails: [UUID: [DataAttachmentThumbnail]]?
    private var operation: Task<Void, Never>?
    private weak var observedEnvironment: AppEnvironment?
    private var storageSubscriptions = Set<AnyCancellable>()
    private var needsStorageUpdate = false

    func observeStorage(environment: AppEnvironment) {
        guard observedEnvironment !== environment else { return }
        storageSubscriptions.removeAll()
        observedEnvironment = environment
        NotificationCenter.default.publisher(for: ModelContext.didSave)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak environment] notification in
                guard let self, let environment,
                      let context = notification.object as? ModelContext,
                      environment.ownsDataManagementContext(context) else { return }
                self.needsStorageUpdate = true
                self.updateStoredDataIfNeeded()
            }
            .store(in: &storageSubscriptions)
        environment.chatSessionsViewModel.$hasActiveTextRequests
            .combineLatest(environment.chatSessionsViewModel.$isRealtimeVoiceLocked)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStoredDataIfNeeded() }
            .store(in: &storageSubscriptions)
    }

    private func updateStoredDataIfNeeded() {
        guard needsStorageUpdate, !isBusy, preview == nil, passwordPrompt == nil,
              let environment = observedEnvironment,
              !environment.chatSessionsViewModel.hasDataTransferBlockingActivity else { return }
        run(.loadCatalog, clearsError: false) {
            if self.catalog != nil || self.cleanupReport != nil {
                try await self.readStoredData(environment: environment)
            } else {
                self.needsStorageUpdate = false
            }
            self.usage = try await Self.background { try DataStorageInspector.measure() }
        }
    }

    func progressMessage(for kind: OperationKind) -> String? {
        progress?.kind == kind ? progress?.message : nil
    }

    func refreshUsage() {
        run(.loadUsage) {
            self.usage = try await Self.background { try DataStorageInspector.measure() }
        }
    }

    func clean(_ category: DataCleanupCategory) {
        run(category == .networkCache ? .cleanNetworkCache : .cleanTemporaryFiles) {
            self.usage = try await Self.background {
                try DataStorageInspector.clean(category)
                return try DataStorageInspector.measure()
            }
        }
    }

    func exportBackup(password: String?, environment: AppEnvironment, commitEdits: @escaping () -> Void) {
        run(.exportBackup, message: String(localized: "DATA_PREPARING_EXPORT", defaultValue: "Preparing Export...")) {
            commitEdits()
            let snapshot = try await environment.stageRawDataExport(includeAPIKeys: password != nil)
            self.progress?.message = String(localized: "DATA_COMPRESSING", defaultValue: "Compressing Data...")
            do {
                self.preparedExport = try await Self.background {
                    try DataPreparedExport(archive: snapshot.archive(password: password), source: .backup)
                }
            } catch {
                snapshot.discardInBackground()
                throw error
            }
        }
    }

    func exportUnusedFiles(_ files: [DataUnusedFile]) {
        guard !files.isEmpty else { return }
        run(.exportUnusedFiles, message: String(localized: "DATA_PREPARING_EXPORT", defaultValue: "Preparing Export...")) {
            self.preparedExport = try await Self.background {
                try DataPreparedExport(archive: DataUnusedFileInspector.export(files), source: .unusedFiles)
            }
        }
    }

    func finishExport(source: DataPreparedExport.Source, error: Error? = nil) {
        if preparedExport?.source == source { preparedExport = nil }
        if let error { errorMessage = error.localizedDescription }
    }

    func importBackup(_ url: URL, password: String? = nil, environment: AppEnvironment, commitEdits: @escaping () -> Void) {
        run(.readImport, message: String(localized: "DATA_READING_IMPORT", defaultValue: "Reading Import File...")) {
            self.passwordRejected = false
            let incoming: DataBackupReadResult
            do {
                incoming = try await Self.background {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    var coordinationError: NSError?
                    var result: Result<DataBackupReadResult, Error> = .failure(DataBackupError.unsupportedFormat)
                    NSFileCoordinator().coordinate(readingItemAt: url, error: &coordinationError) { readableURL in
                        result = Result {
                            try DataBackupArchive.read(readableURL, password: password)
                        }
                    }
                    if let coordinationError { throw coordinationError }
                    return try result.get()
                }
            } catch is DataBackupArchive.PasswordRequired {
                self.passwordPrompt = .unlock(url)
                return
            } catch DataBackupError.invalidEncryptedBackup {
                self.passwordRejected = true
                return
            } catch {
                self.passwordPrompt = nil
                throw error
            }
            self.passwordPrompt = nil
            commitEdits()
            self.progress?.message = String(localized: "DATA_COMPARING", defaultValue: "Comparing Data...")
            let current = try await self.readCurrentData(environment: environment)
            self.preview = try await Self.background { try DataBackupMerge.preview(current: current, incoming: incoming) }
        }
    }

    func confirmImport(environment: AppEnvironment, coordinator: StartupDataCoordinator, commitEdits: @escaping () -> Void) {
        guard let reviewed = preview else { return }
        run(.mergeImport, message: String(localized: "DATA_CHECKING_CHANGES", defaultValue: "Checking for Changes...")) {
            commitEdits()
            @MainActor func requireUnchangedSource() async throws -> AppEnvironment.DataManagementReadVersion {
                try environment.validateDataImportAvailability()
                let documents = try await Self.background { try DocumentImport.plan(reviewed.incoming.documents) }
                guard documents == reviewed.documents,
                      let version = try await environment.validatedDataImportSource(reviewed.original) else {
                    let current = try await self.readCurrentData(environment: environment)
                    self.preview = try await Self.background { try DataBackupMerge.preview(current: current, incoming: reviewed.incoming) }
                    throw DataBackupError.dataChanged
                }
                return version
            }
            _ = try await requireUnchangedSource()
            self.progress?.message = String(localized: "DATA_MERGING", defaultValue: "Merging Data...")
            let plan = try await Self.background { try reviewed.merged.prepareStore() }
            defer { plan.discardInBackground() }
            try Task.checkCancellation()
            let version = try await requireUnchangedSource()
            try await coordinator.installImportedStore(plan, preview: reviewed) {
                try environment.requireCurrentDataImportSource(version)
            }
            self.preview = nil
        }
    }

    func loadCatalog(environment: AppEnvironment, commitEdits: @escaping () -> Void, includeAttachmentThumbnails: Bool = false) {
        run(.loadCatalog) {
            commitEdits()
            try await self.readStoredData(environment: environment, includeCatalog: true, includeThumbnails: includeAttachmentThumbnails)
        }
    }

    func scanData(environment: AppEnvironment, commitEdits: @escaping () -> Void) {
        run(.scanData, message: String(localized: "DATA_CHECKING", defaultValue: "Checking Data...")) {
            self.cleanupReport = nil
            self.unusedFiles = nil
            do { self.unusedFiles = try await Self.background { try DataUnusedFileInspector.scan() } }
            catch { self.errorMessage = error.localizedDescription }
            commitEdits()
            try await self.readStoredData(environment: environment, includeCleanupReport: true)
        }
    }

    func deleteUnusedFiles(_ files: [DataUnusedFile]) {
        guard !files.isEmpty else { return }
        run(.deleteUnusedFiles, message: String(localized: "STORAGE_REMOVING_FILES", defaultValue: "Removing Files...")) {
            // Once deletion starts, always finish reading the actual disk state,
            // including when only part of the selection could be removed.
            let result = await Task.detached(priority: .userInitiated) {
                var errors: [String] = []
                do { try DataUnusedFileInspector.delete(files) }
                catch { errors.append(error.localizedDescription) }
                var remaining: [DataUnusedFile]?
                var usage: DataStorageUsage?
                do { remaining = try DataUnusedFileInspector.scan() }
                catch { errors.append(error.localizedDescription) }
                do { usage = try DataStorageInspector.measure() }
                catch { errors.append(error.localizedDescription) }
                return (remaining, usage, errors)
            }.value
            self.unusedFiles = result.0
            self.usage = result.1
            if !result.2.isEmpty { self.errorMessage = result.2.joined(separator: "\n") }
        }
    }

    func apply(_ mutation: DataManagementMutation, revision: SHA256.Digest,
               environment: AppEnvironment, commitEdits: @escaping () -> Void,
               completion: @escaping () -> Void) {
        let kind: OperationKind = switch mutation {
        case .deleteChats: .deleteChats
        case .deleteAttachments, .deleteAllAttachments: .deleteAttachments
        case .deletePreference: .deletePreference
        case .deleteModelData: .deleteModelData
        case .deleteIssues: .deleteIssues
        case .recoverUnowned: .recoverMessages
        }
        run(kind, message: String(localized: "DATA_APPLYING_CHANGES", defaultValue: "Applying Data Changes...")) {
            commitEdits()
            do {
                try await environment.applyDataManagementMutation(mutation, revision: revision)
            } catch is CancellationError {
                throw CancellationError()
            } catch DataBackupError.dataChanged {
                // Refresh the reviewed data, never replay a destructive operation
                // against a version that the user has not confirmed.
                try await self.readStoredData(environment: environment)
                self.errorMessage = String(localized: "DATA_DELETE_PREVIEW_CHANGED", defaultValue: "Your data changed. Review the updated list before continuing. No data was deleted.")
                return
            } catch {
                self.errorMessage = String(localized: "DATA_ERROR_SAVE_NO_DELETION", defaultValue: "Changes could not be saved. No data was deleted.") + "\n" + error.localizedDescription
                return
            }
            do {
                try await environment.synchronizeDataManagementChanges(mutation)
                try await self.readStoredData(environment: environment)
                self.usage = try await Self.background { try DataStorageInspector.measure() }
                completion()
            } catch {
                self.errorMessage = String(localized: "DATA_ERROR_REFRESH_AFTER_SAVE", defaultValue: "Changes were saved, but the updated data could not be displayed.") + "\n" + error.localizedDescription
            }
        }
    }

    private func readStoredData(environment: AppEnvironment, includeCatalog: Bool = false, includeThumbnails: Bool = false, includeCleanupReport: Bool = false) async throws {
        let catalog = includeCatalog || self.catalog != nil
        let thumbnails = includeThumbnails || attachmentThumbnails != nil
        let cleanup = includeCleanupReport || cleanupReport != nil
        needsStorageUpdate = false
        let staged = try await environment.stageDataManagementRead()
        defer { staged.discardInBackground() }
        let snapshot = try await Self.background {
            try DataManagementStore.snapshot(at: staged.directory.appendingPathComponent(staged.contentsName),
                includeCatalog: catalog, includeThumbnails: thumbnails, includeCleanupReport: cleanup)
        }
        self.catalog = snapshot.catalog
        attachmentThumbnails = snapshot.thumbnails
        cleanupReport = snapshot.cleanupReport
    }

    private func readCurrentData(environment: AppEnvironment) async throws -> DataBackupReadResult {
        let staged = try await environment.stageDataManagementRead(includeAPIKeys: true)
        defer { staged.discardInBackground() }
        return try await Self.background {
            guard let credentials = staged.credentials else { throw DataBackupError.unsupportedFormat }
            let contents = staged.directory.appendingPathComponent(staged.contentsName)
            return try AppDataBackup.recover(from: contents.appendingPathComponent("default.store"),
                credentials: credentials, allowSourceSidecarCreation: true)
        }
    }

    private func run(_ kind: OperationKind, message: String = String(localized: "DATA_PROCESSING", defaultValue: "Processing Data..."), clearsError: Bool = true, _ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        progress = OperationProgress(kind: kind, message: message)
        if clearsError { errorMessage = nil }
        operation = Task {
            defer {
                self.progress = nil
                self.operation = nil
                self.updateStoredDataIfNeeded()
            }
            do { try await work() }
            catch is CancellationError { }
            catch { self.errorMessage = error.localizedDescription }
        }
    }

    static func loadVerifiedPreview<T: Sendable>(
        environment: AppEnvironment,
        expectedRevision: SHA256.Digest?,
        load: @escaping @Sendable (DataPreviewSnapshot) throws -> T
    ) async throws -> T {
        let snapshot = DataPreviewSnapshot(try await environment.stageDataManagementRead())
        let result = try await background {
            guard try AppDataBackup.sourceRevision(at: snapshot.storeURL) == expectedRevision else {
                throw DataBackupError.dataChanged
            }
            return try load(snapshot)
        }
        try Task.checkCancellation()
        return result
    }

    static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let value = try work()
            try Task.checkCancellation()
            return value
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

nonisolated final class DataPreparedExport: Sendable {
    enum Source: Sendable { case backup, unusedFiles }

    let source: Source
    let archive: RawDataExport
    #if os(macOS)
    let document: DataBackupDocument
    #endif

    init(archive: RawDataExport, source: Source) throws {
        self.archive = archive
        self.source = source
        #if os(macOS)
        document = DataBackupDocument(url: archive.url)
        #endif
    }

    deinit { archive.discardInBackground() }
}
