//
//  AppEnvironment.swift
//  Mallow
//
//  Created by OpenAI Codex on 2025/03/16.
//

import Foundation
import Combine
#if os(macOS)
import AppKit
#endif
import CryptoKit
import SwiftUI
import SwiftData

/// Central place to build and share app-scoped dependencies.
@MainActor
final class AppEnvironment: ObservableObject {
    let audioManager: GlobalAudioManager
    let settingsManager: SettingsManager
    let chatSessionsViewModel: ChatSessionsViewModel
    let speechInputManager: SpeechInputManager
    let errorCenter: AppErrorCenter
    let voiceOverlayViewModel: MallowOverlayViewModel
    let reachabilityMonitor: ServerReachabilityMonitor
#if os(macOS)
    let realtimeVoiceWindowController: RealtimeVoiceWindowController
#endif

    private let chatRuntimeCoordinator: AppChatRuntimeCoordinator
    private let keepAwakeCoordinator: AppKeepAwakeCoordinator
    private var boundModelContainer: ModelContainer?
    private var settingsModelContext: ModelContext?
    private var sessionsModelContext: ModelContext?
    @Published private(set) var didStart = false
    private var connectionMonitoringActive: Bool?
    private var subscriptions: Set<AnyCancellable> = []

    init(
        audioManager: GlobalAudioManager? = nil,
        settingsManager: SettingsManager? = nil,
        chatSessionsViewModel: ChatSessionsViewModel? = nil,
        speechInputManager: SpeechInputManager? = nil,
        errorCenter: AppErrorCenter? = nil,
        reachabilityMonitor: ServerReachabilityMonitor? = nil
    ) {
        // Resolve defaults inside the main-actor initializer to avoid crossing actor boundaries
        // in Swift 6 default argument evaluation.
        self.audioManager = audioManager ?? .shared
        self.settingsManager = settingsManager ?? .shared
        self.speechInputManager = speechInputManager ?? .shared
        self.errorCenter = errorCenter ?? .shared
        self.reachabilityMonitor = reachabilityMonitor ?? .shared
        self.chatSessionsViewModel = chatSessionsViewModel ?? ChatSessionsViewModel(
            settingsManager: self.settingsManager,
            reachability: self.reachabilityMonitor,
            audioManager: self.audioManager,
            repository: SwiftDataChatSessionRepository(onSaveError: { [errorCenter = self.errorCenter] error in
                guard let error else {
                    errorCenter.clear(category: .dataSaving)
                    return
                }
                errorCenter.publishCritical(
                    title: String(localized: "DATA_SAVING_ISSUE", defaultValue: "Data Saving Issue"),
                    message: String(format: NSLocalizedString(
                        "CHAT_SAVE_FAILED", value: "Your latest chat changes could not be saved. They may be lost if you close the app.\n%@",
                        comment: "Chat save failure notice followed by the underlying error"
                    ), error.localizedDescription),
                    category: .dataSaving
                )
            })
        )
        AppHaptics.configure { [settingsManager = self.settingsManager] in
            settingsManager.hapticFeedbackEnabled
        }
        self.voiceOverlayViewModel = MallowOverlayViewModel(
            speechInputManager: self.speechInputManager,
            audioManager: self.audioManager,
            errorCenter: self.errorCenter,
            settingsManager: self.settingsManager,
            reachabilityMonitor: self.reachabilityMonitor
        )
        self.chatRuntimeCoordinator = AppChatRuntimeCoordinator(
            settingsManager: self.settingsManager,
            chatSessionsViewModel: self.chatSessionsViewModel,
            reachabilityMonitor: self.reachabilityMonitor
        )
        self.keepAwakeCoordinator = AppKeepAwakeCoordinator(
            chatSessionsViewModel: self.chatSessionsViewModel,
            audioManager: self.audioManager,
            voiceOverlayViewModel: self.voiceOverlayViewModel
        )
#if os(macOS)
        self.realtimeVoiceWindowController = RealtimeVoiceWindowController(
            overlayViewModel: self.voiceOverlayViewModel,
            errorCenter: self.errorCenter
        )
        Publishers.Merge(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in true },
            NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification).map { _ in false }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] active in
            self?.updateConnectionMonitoring(isActive: active)
        }
        .store(in: &subscriptions)
#endif
        self.settingsManager.modelCatalogController.connectionReporter = { [reachabilityMonitor = self.reachabilityMonitor] observation in
            reachabilityMonitor.record(observation, for: .chat)
        }
        self.settingsManager.presetApplyController.connectionReporter = { [reachabilityMonitor = self.reachabilityMonitor] observation in
            reachabilityMonitor.record(observation, for: .tts)
        }
        self.audioManager.connectionReporter = { [reachabilityMonitor = self.reachabilityMonitor] observation in
            DispatchQueue.main.async {
                reachabilityMonitor.record(observation, for: .tts)
            }
        }
        self.voiceOverlayViewModel.$isPresented
            .combineLatest(self.audioManager.$isRealtimeMode)
            .map { $0 || $1 }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] active in
                self?.chatSessionsViewModel.updateRealtimeVoiceLock(active)
            }
            .store(in: &subscriptions)
    }

    /// Binds the only persistent container before the data-backed UI is published.
    func start(with container: ModelContainer) async {
        guard await bindModelContainer(container) else { return }

        guard !didStart else { return }
        didStart = true
        chatRuntimeCoordinator.start()
    }

    /// Reset Data replaces the container, so the same app-scoped environment
    /// must accept a new persistent container.
    @discardableResult
    func bindModelContainer(_ container: ModelContainer) async -> Bool {
        guard boundModelContainer !== container else { return true }

        // Settings and conversations use isolated contexts backed by the same
        // container. A settings transaction can no longer flush or roll back a
        // throttled chat write, and separate app scenes cannot rebind each other.
        let settingsContext = ModelContext(container)
        guard await settingsManager.attach(context: settingsContext) else { return false }

        let sessionsContext = ModelContext(container)
        guard chatSessionsViewModel.attach(context: sessionsContext) else {
            settingsManager.detachPersistentStore()
            return false
        }

        boundModelContainer = container
        settingsModelContext = settingsContext
        sessionsModelContext = sessionsContext
        chatSessionsViewModel.refreshChatConfigurationIfNeeded()
        return true
    }

    func stageRawDataExport(includeAPIKeys: Bool) async throws -> RawDataExport.StagedSnapshot {
        return try await stageDataSnapshot(sources: RawDataExport.applicationSources(), includeAPIKeys: includeAPIKeys)
    }

    func stageDataManagementRead(includeAPIKeys: Bool = false) async throws -> RawDataExport.StagedSnapshot {
        let current = StartupPersistentStore.defaultURL
        let sources = Dictionary(uniqueKeysWithValues: ["", "-wal", "-shm", ".images"].map {
            ("default.store" + $0, URL(fileURLWithPath: current.path + $0))
        })
        return try await stageDataSnapshot(sources: sources, includeAPIKeys: includeAPIKeys)
    }

    private func stageDataSnapshot(sources: [String: URL], includeAPIKeys: Bool) async throws -> RawDataExport.StagedSnapshot {
        await settingsManager.pendingChatServerEdit?.value
        try flushForDataManagement()
        guard let containerID = boundModelContainer.map(ObjectIdentifier.init) else { throw ChatSessionRepositoryReadError.contextUnavailable }
        let lease = ChatImageStore.retainFiles(at: StartupPersistentStore.defaultURL)
        let imageDirectoryPath = ChatImageStore.directory(for: StartupPersistentStore.defaultURL).path
        let backgroundSources = sources.filter { $0.key == "Documents" || $0.value.path == imageDirectoryPath }
        // Pin the database and preset identities before yielding. An intervening
        // key change invalidates the snapshot rather than mixing two revisions.
        let presetIDs: Set<UUID>?
        if includeAPIKeys {
            guard let settingsModelContext else { throw ChatSessionRepositoryReadError.contextUnavailable }
            presetIDs = Set(try settingsModelContext.fetch(FetchDescriptor<ChatServerPreset>()).map(\.id))
        } else {
            presetIDs = nil
        }
        let revision = KeychainStore.revision
        let staged = try RawDataExport.stage(sources: sources.filter { backgroundSources[$0.key] == nil })
        let worker = Task.detached(priority: .userInitiated) {
            var snapshot = staged
            if let presetIDs { snapshot.credentials = try DataBackupCredentials.read(presetIDs: presetIDs) }
            try withExtendedLifetime(lease) { try snapshot.append(sources: backgroundSources) }
            return snapshot
        }
        do {
            let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !includeAPIKeys || (settingsManager.pendingChatServerEdit == nil && revision == KeychainStore.revision) else {
                throw DataBackupError.dataChanged
            }
            try Task.checkCancellation()
            guard boundModelContainer.map(ObjectIdentifier.init) == containerID else { throw DataBackupError.dataChanged }
            return snapshot
        } catch {
            staged.discardInBackground()
            throw error
        }
    }

    func ownsDataManagementContext(_ context: ModelContext) -> Bool {
        context.container === boundModelContainer
    }

    struct DataManagementReadVersion {
        fileprivate let containerID: ObjectIdentifier
        fileprivate let files: DataStoreFileVersion
        fileprivate let lease: ChatImageStore.ReadLease
        fileprivate let keychainRevision = KeychainStore.revision
    }

    func validatedDataImportSource(_ reviewed: DataBackupReadResult) async throws -> DataManagementReadVersion? {
        guard let version = try await validatedDataManagementSource(reviewed.sourceRevision) else { return nil }
        let ids = Set(reviewed.snapshot.chatServers.map(\.id))
        let current = try await Task.detached(priority: .userInitiated) {
            try DataBackupCredentials.read(presetIDs: ids)
        }.value
        guard current == reviewed.snapshot.credentials, version.keychainRevision == KeychainStore.revision else { return nil }
        return version
    }

    private func validatedDataManagementSource(_ revision: SHA256.Digest) async throws -> DataManagementReadVersion? {
        await settingsManager.pendingChatServerEdit?.value
        try flushForDataManagement()
        guard let containerID = boundModelContainer.map(ObjectIdentifier.init) else { throw ChatSessionRepositoryReadError.contextUnavailable }
        let storeURL = StartupPersistentStore.defaultURL
        let lease = ChatImageStore.retainFiles(at: storeURL)
        let version = DataManagementReadVersion(containerID: containerID, files: try DataStoreFileVersion(at: storeURL), lease: lease)
        let worker = Task.detached(priority: .userInitiated) {
            try withExtendedLifetime(lease) { try AppDataBackup.sourceRevision(at: storeURL) }
        }
        let actual = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        try flushForDataManagement()
        guard boundModelContainer.map(ObjectIdentifier.init) == containerID,
              try DataStoreFileVersion(at: storeURL) == version.files,
              actual == revision else { return nil }
        return version
    }

    private func requireCurrentDataManagementSource(_ version: DataManagementReadVersion) throws {
        try flushForDataManagement()
        guard boundModelContainer.map(ObjectIdentifier.init) == version.containerID,
              try DataStoreFileVersion(at: StartupPersistentStore.defaultURL) == version.files else {
            throw DataBackupError.dataChanged
        }
    }

    func requireCurrentDataImportSource(_ version: DataManagementReadVersion) throws {
        try validateDataImportAvailability()
        try requireCurrentDataManagementSource(version)
        guard version.keychainRevision == KeychainStore.revision else { throw DataBackupError.dataChanged }
    }

    private func flushForDataManagement() throws {
        guard settingsManager.pendingChatServerEdit == nil else { throw DataBackupError.dataChanged }
        guard boundModelContainer != nil else { throw ChatSessionRepositoryReadError.contextUnavailable }
        if let failure = settingsManager.settingsWriteFailure { throw NSError(domain: "DataTransferSettings", code: 1, userInfo: [NSLocalizedDescriptionKey: failure.message]) }
        try chatSessionsViewModel.flushForDataTransfer()
        try settingsManager.persistence.saveContextOrThrow(label: "prepare data transfer")
    }

    func validateDataImportAvailability() throws {
        guard !chatSessionsViewModel.hasDataTransferBlockingActivity,
              !voiceOverlayViewModel.isPresented, !speechInputManager.isRecording,
              !audioManager.isAudioPlaying, !audioManager.hasPendingTTSSynthesisWork() else { throw DataBackupError.activityInProgress }
    }

    func applyDataManagementMutation(_ mutation: DataManagementMutation, revision: SHA256.Digest) async throws {
        guard let version = try await validatedDataManagementSource(revision) else { throw DataBackupError.dataChanged }
        try validateDataImportAvailability()
        try requireCurrentDataManagementSource(version)
        guard boundModelContainer != nil,
              let sessionsContext = sessionsModelContext,
              let settingsContext = settingsModelContext else { throw ChatSessionRepositoryReadError.contextUnavailable }
        let storeURL = StartupPersistentStore.defaultURL
        let context: ModelContext
        switch mutation {
        case .deletePreference, .deleteModelData: context = settingsContext
        default: context = sessionsContext
        }
        let autosaveEnabled = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosaveEnabled }
        do {
            try ChatImageStore.withWriteTransaction(for: context) {
                try mutation.apply(in: context, storeURL: storeURL)
                try Task.checkCancellation()
                try ChatImageStore.persistPending(in: context)
                try context.save()
            }
        } catch {
            context.rollback()
            throw error
        }
    }

    func synchronizeDataManagementChanges(_ mutation: DataManagementMutation) async throws {
        guard let container = boundModelContainer else { throw ChatSessionRepositoryReadError.contextUnavailable }
        if mutation.changesSettings {
            // Replace the settings projection after a committed maintenance write.
            // Its editing-context identity also prevents stale settings forms from
            // writing their previous values back over the deletion.
            let updatedSettingsContext = ModelContext(container)
            guard await settingsManager.attach(context: updatedSettingsContext) else {
                throw DataBackupError.integrityCheckFailed
            }
            settingsModelContext = updatedSettingsContext
        }
        let modifiesChatRecords: Bool
        switch mutation {
        case .deletePreference, .deleteModelData:
            modifiesChatRecords = false
        default:
            modifiesChatRecords = true
        }
        if modifiesChatRecords {
            guard chatSessionsViewModel.didApplyDataManagementChanges(deletedIDs: mutation.deletedChatIDs) else {
                throw DataBackupError.integrityCheckFailed
            }
        }
        chatSessionsViewModel.refreshChatConfigurationIfNeeded()
        if modifiesChatRecords {
            try ChatImageStore.removeUnreferencedFiles(at: StartupPersistentStore.defaultURL)
        }
    }

    func prepareForClearingAllAppData() {
        chatRuntimeCoordinator.stop()
        didStart = false
        quiescePersistentStore()
        voiceOverlayViewModel.dismiss()
        speechInputManager.stopRecording(finalize: false)
        audioManager.resetPlayer()
        settingsManager.prepareForClearingAllAppData()
        MessageRenderCache.shared.clear()
        errorCenter.clear()
    }

    func quiescePersistentStore() {
        chatSessionsViewModel.detachPersistentStore()
        settingsManager.detachPersistentStore()
        sessionsModelContext = nil
        settingsModelContext = nil
        boundModelContainer = nil
    }

    func updateConnectionMonitoring(for scenePhase: ScenePhase) {
#if os(macOS)
        // The voice window is an AppKit window, outside SwiftUI's scene tracking.
        updateConnectionMonitoring(isActive: NSApp.isActive)
#else
        updateConnectionMonitoring(isActive: scenePhase == .active)
#endif
    }

    private func updateConnectionMonitoring(isActive active: Bool) {
        guard connectionMonitoringActive != active else { return }
        connectionMonitoringActive = active
        reachabilityMonitor.setActive(active)
        if !active {
            voiceOverlayViewModel.cancelConnectivityTask()
        } else if voiceOverlayViewModel.isPresented,
                  voiceOverlayViewModel.state == .connecting,
                  !voiceOverlayViewModel.isStartingRecording {
            voiceOverlayViewModel.beginConnectivityPreflight()
        }
    }

    func updatePersistenceMode(for scenePhase: ScenePhase) {
        let shouldForceImmediateSaves = scenePhase != .active
        chatSessionsViewModel.setImmediatePersistenceEnabled(shouldForceImmediateSaves)
    }

}

@MainActor
extension GlobalAudioManager {
    static let shared = GlobalAudioManager(
        ttsSettingsSnapshotProvider: { SettingsManager.shared.ttsSettingsSnapshot },
        noticePublisher: AppErrorCenter.shared
    )
}
