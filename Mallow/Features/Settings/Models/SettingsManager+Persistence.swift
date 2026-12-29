//
//  SettingsManager+Persistence.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation
import SwiftData

extension SettingsManager {
    // SwiftData context injected from the app or root view.
    @discardableResult
    func attach(context: ModelContext) async -> Bool {
        guard self.context !== context else { return true }
        let loaded: SettingsPersistenceLoad
        do {
            let chatPresets = try SettingsPresetStore.fetch(ChatServerPreset.self, from: context)
            guard let attached = try await persistence.attach(
                context: context,
                chatAPIKeyForPreset: { [chatAPIKeyStore] id in
                    // Use the same selection as preset repair, including a missing or stale ID.
                    let selected = SettingsPresetStore.selected(in: chatPresets, id: id) ?? chatPresets.first
                    guard let selected else { return "" }
                    return await chatAPIKeyStore.load(for: selected.id)
                },
                defaultHapticFeedbackEnabled: SettingsDefaults.hapticFeedbackEnabled,
                defaultAPIAdvancedSettings: SettingsDefaults.apiAdvancedSettings,
                deferSave: true
            ) else {
                return false
            }
            loaded = attached

            isCoalescingPersistenceWrites = true
            applyLoadedState(loaded.loadedState)
            applyPendingStoredPreferences()
            try reloadAndRepairPresetStoresAfterAttach(chatPresets: chatPresets)
        } catch {
            isCoalescingPersistenceWrites = false
            // Startup initialization is one transaction. Discard changes
            // staged before a later read failed, so the settings
            // context cannot retain a partially initialized in-memory store.
            persistence.discardBinding()
            onPersistentStoreReadFailure?(error)
            return false
        }

        isCoalescingPersistenceWrites = false
        do {
            try persistence.saveContextOrThrow(label: "initialize settings stores")
        } catch {
            // The store was readable and the initialization transaction remains
            // coherent in this isolated settings context. Keep the binding live
            // so a later settings save can retry it without blocking startup or
            // routing an ordinary write failure to destructive recovery.
            reportSettingsWriteFailure(error)
        }
        storeReloadRevision &+= 1
        return true
    }

    func prepareForClearingAllAppData() {
        modelCatalogController.cancel()
        presetApplyController.reset()
        pendingPreferences = PendingStoredPreferences()
        readyChatModelCatalog = nil
        chatModelCatalogState = .empty
        clearSettingsWriteFailure()
        applyLoadedState(AppSettingsStore.loadedState(
            from: AppSettings(), chatAPIKey: "",
            defaultAPIAdvancedSettings: SettingsDefaults.apiAdvancedSettings
        ))
    }

    func detachPersistentStore() {
        isCoalescingPersistenceWrites = false
        persistence.discardBinding()
        voiceServerPresets = []
        chatServerPresets = []
        presets = []
        systemPromptPresets = []
        selectedVoiceServerPresetID = nil
        selectedChatServerPresetID = nil
        selectedPresetID = nil
        selectedNormalSystemPromptPresetID = nil
        selectedVoiceSystemPromptPresetID = nil
    }

    func applyLoadedState(_ loadedState: AppSettingsLoadedState) {
        serverSettings = loadedState.serverSettings
        modelSettings = loadedState.modelSettings
        chatSettings = loadedState.chatSettings
        voiceSettings = loadedState.voiceSettings
        developerModeEnabled = loadedState.developerModeEnabled
        hapticFeedbackEnabled = loadedState.hapticFeedbackEnabled
        apiAdvancedSettings = loadedState.apiAdvancedSettings
        toolUseSettings = loadedState.toolUseSettings
        selectedVoiceServerPresetID = loadedState.selectedVoiceServerPresetID
        selectedChatServerPresetID = loadedState.selectedChatServerPresetID
        selectedPresetID = loadedState.selectedPresetID
        selectedNormalSystemPromptPresetID = loadedState.selectedNormalSystemPromptPresetID
        selectedVoiceSystemPromptPresetID = loadedState.selectedVoiceSystemPromptPresetID
        chatModelCapabilityStore = loadedState.modelCapabilities
    }

    func saveContext(label: String) {
        guard !isCoalescingPersistenceWrites else { return }
        persistence.saveContext(label: label)
    }

    func saveChatModelPreferences() {
        guard let entity, context != nil else { return }
        do {
            try chatModelCapabilityStore.savePreferences(to: entity)
            guard !isCoalescingPersistenceWrites else { return }
            try persistence.saveContextOrThrow(label: "save chat model preferences")
        } catch {
            reportSettingsWriteFailure(error)
        }
    }

    func updateModelSettings(modelId: String, language: String, autoSplit: String) {
        let next = ModelSettings(modelId: modelId, language: language, autoSplit: autoSplit)
        guard next != modelSettings else { return }
        modelSettings = next
        persistEntityUpdate("save model settings") { e in
            e.modelId = next.modelId
            e.language = next.language
            e.autoSplit = next.autoSplit
        }
    }

    func updateVoiceSettings(
        enableStreaming: Bool,
        provider: TTSProvider,
        appleSpeechVoiceIdentifier: String?,
        personalVoiceIdentifier: String?
    ) {
        let next = VoiceSettings(
            enableStreaming: enableStreaming,
            provider: provider,
            appleSpeechVoiceIdentifier: appleSpeechVoiceIdentifier,
            personalVoiceIdentifier: personalVoiceIdentifier
        )
        guard next != voiceSettings else { return }
        voiceSettings = next
        persistEntityUpdate("save voice settings") { e in
            e.enableStreaming = next.enableStreaming
            e.ttsProviderRawValue = next.provider.rawValue
            e.appleSpeechVoiceIdentifier = next.appleSpeechVoiceIdentifier
            e.personalVoiceIdentifier = next.personalVoiceIdentifier
        }
    }

    func updateDeveloperModeEnabled(_ enabled: Bool) {
        guard developerModeEnabled != enabled else { return }
        developerModeEnabled = enabled
        guard entity != nil, context != nil else {
            pendingPreferences.developerModeEnabled = enabled
            return
        }
        persistEntityUpdate("save developer mode") { $0.developerModeEnabled = enabled }
    }

    func updateHapticFeedbackEnabled(_ enabled: Bool) {
        guard hapticFeedbackEnabled != enabled else { return }
        hapticFeedbackEnabled = enabled
        guard entity != nil, context != nil else {
            pendingPreferences.hapticFeedbackEnabled = enabled
            return
        }
        persistEntityUpdate("save haptic feedback") { $0.hapticFeedbackEnabled = enabled }
    }

    func updateAPIAdvancedSettings(_ settings: APIAdvancedSettings) {
        let next = settings.sanitized
        guard next != apiAdvancedSettings else { return }
        apiAdvancedSettings = next
        guard entity != nil, context != nil else {
            pendingPreferences.apiAdvancedSettings = next
            return
        }
        persistEntityUpdate("save API advanced settings") {
            $0.apiAdvancedSettingsJSON = APIAdvancedSettingsCodec.encode(next)
        }
    }

    func updateToolUseSettings(_ settings: ToolUseSettings) {
        guard settings != toolUseSettings else { return }
        toolUseSettings = settings
        guard entity != nil, context != nil else {
            pendingPreferences.toolUseSettings = settings
            return
        }
        persistEntityUpdate("save tool-use settings") {
            $0.toolUseSettingsJSON = ToolUseSettingsCodec.encode(settings)
        }
    }

    func resetDeveloperSettingsToDefaults() {
        updateAPIAdvancedSettings(SettingsDefaults.apiAdvancedSettings)
        updateToolUseSettings(toolUseSettings.resettingDeveloperRequestPolicyToDefaults())
    }

    func saveServerSettings(_ settings: ServerSettings) {
        persistEntityUpdate("save server settings") { e in
            e.serverAddress = settings.serverAddress
            e.textLang = settings.textLang
        }
    }

    func saveChatSettings(_ settings: ChatSettings) {
        persistEntityUpdate("save chat settings") { e in
            e.apiURL = settings.apiURL
            e.selectedModel = settings.selectedModel
        }
    }

    private func persistEntityUpdate(_ label: String, _ update: (AppSettings) -> Void) {
        guard let entity, context != nil else { return }
        update(entity)
        saveContext(label: label)
    }

    private func applyPendingStoredPreferences() {
        let pending = pendingPreferences
        pendingPreferences = PendingStoredPreferences()

        if let value = pending.developerModeEnabled {
            developerModeEnabled = value
            persistEntityUpdate("apply pending developer mode") { $0.developerModeEnabled = value }
        }
        if let value = pending.hapticFeedbackEnabled {
            hapticFeedbackEnabled = value
            persistEntityUpdate("apply pending haptic feedback") { $0.hapticFeedbackEnabled = value }
        }
        if let value = pending.apiAdvancedSettings?.sanitized {
            apiAdvancedSettings = value
            persistEntityUpdate("apply pending API advanced settings") {
                $0.apiAdvancedSettingsJSON = APIAdvancedSettingsCodec.encode(value)
            }
        }
        if let value = pending.toolUseSettings {
            toolUseSettings = value
            persistEntityUpdate("apply pending tool-use settings") {
                $0.toolUseSettingsJSON = ToolUseSettingsCodec.encode(value)
            }
        }
    }
}
