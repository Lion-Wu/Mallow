//
//  AppChatRuntimeCoordinator.swift
//  Mallow
//
//  Created by OpenAI Codex on 2026/06/13.
//

import Combine
import Foundation

@MainActor
final class AppChatRuntimeCoordinator {
    private struct ChatEndpointSignature: Equatable {
        let apiURL: String
        let apiKey: String
        let formatPreference: ChatAPIFormatPreference
    }

    private struct ChatRuntimeSignature: Equatable {
        let settings: ChatSettings
        let selectedPresetID: UUID?
        let formatPreference: ChatAPIFormatPreference
    }

    private let settingsManager: SettingsManager
    private let chatSessionsViewModel: ChatSessionsViewModel
    private let reachabilityMonitor: ServerReachabilityMonitor
    private var cancellables: Set<AnyCancellable> = []
    private var reachabilityTask: Task<Void, Never>?
    private var didStart = false
    private var generation = UUID()
    private var launchTask: Task<Void, Never>?

    init(
        settingsManager: SettingsManager,
        chatSessionsViewModel: ChatSessionsViewModel,
        reachabilityMonitor: ServerReachabilityMonitor
    ) {
        self.settingsManager = settingsManager
        self.chatSessionsViewModel = chatSessionsViewModel
        self.reachabilityMonitor = reachabilityMonitor
    }

    func start() {
        guard !didStart else { return }
        didStart = true

        observeSettingsChanges()
        startReachabilityMonitoring()
        startLaunchTasks()
    }

    func stop() {
        generation = UUID()
        didStart = false
        cancellables.removeAll()
        reachabilityTask?.cancel()
        reachabilityTask = nil
        launchTask?.cancel()
        launchTask = nil
        reachabilityMonitor.stopMonitoring()
    }

    private func startLaunchTasks() {
        // The startup catalog request also establishes the text server's connection state.
        settingsManager.fetchAvailableChatModels()
        launchTask = Task { [settingsManager, reachabilityMonitor] in
            guard !Task.isCancelled else { return }
            let snapshot = settingsManager.serverReachabilitySnapshot
            guard snapshot.requiresTTSNetworkService else { return }
            if settingsManager.selectedPresetApplyRequest() != nil {
                // Applying the voice preset already contacts this server; do not probe it too.
                await settingsManager.applyPresetOnLaunchIfNeeded()
            } else {
                await reachabilityMonitor.checkAll(snapshot: snapshot, services: [.tts])
            }
        }
    }

    private func observeSettingsChanges() {
        let chatPresetFormatChanges = settingsManager.$chatSettings
            .combineLatest(
                settingsManager.$chatServerPresets,
                settingsManager.$selectedChatServerPresetID.removeDuplicates()
            )
            .map { settings, presets, selectedID in
                ChatRuntimeSignature(
                    settings: settings,
                    selectedPresetID: selectedID,
                    formatPreference: ChatServerPresetStore.apiFormatPreference(for: selectedID, in: presets)
                )
            }
            .removeDuplicates()

        Publishers.MergeMany([
            chatPresetFormatChanges.map { _ in () }.eraseToAnyPublisher(),
            settingsManager.$apiAdvancedSettings.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settingsManager.$developerModeEnabled.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settingsManager.chatModelCapabilityChanges.receive(on: RunLoop.main).removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        ])
        .sink { [weak self] in
            self?.chatSessionsViewModel.refreshChatConfigurationIfNeeded()
        }
        .store(in: &cancellables)

        chatPresetFormatChanges
            .map { signature in
                ChatEndpointSignature(
                    apiURL: signature.settings.apiURL.trimmingCharacters(in: .whitespacesAndNewlines),
                    apiKey: signature.settings.apiKey,
                    formatPreference: signature.formatPreference
                )
            }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                let generation = self.generation
                Task { [weak self] in
                    guard let self, self.didStart, self.generation == generation else { return }
                    self.settingsManager.fetchAvailableChatModels()
                }
            }
            .store(in: &cancellables)

        settingsManager.$serverSettings
            .map { $0.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines) }
            .combineLatest(settingsManager.$voiceSettings.map(\.provider))
            .removeDuplicates { $0 == $1 }
            .dropFirst()
            .sink { [weak self] _ in
                self?.kickReachabilityCheck()
            }
            .store(in: &cancellables)
    }

    private func startReachabilityMonitoring() {
        reachabilityMonitor.startMonitoring(
            snapshotProvider: { [settingsManager] in settingsManager.serverReachabilitySnapshot }
        )
    }

    private func kickReachabilityCheck() {
        reachabilityTask?.cancel()
        reachabilityTask = Task { [settingsManager, reachabilityMonitor] in
            await reachabilityMonitor.checkAll(snapshot: settingsManager.serverReachabilitySnapshot, services: [.tts])
        }
    }
}
