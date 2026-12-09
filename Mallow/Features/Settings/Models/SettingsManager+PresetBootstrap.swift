//
//  SettingsManager+PresetBootstrap.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation

extension SettingsManager {
    func reloadAndRepairPresetStoresAfterAttach() throws {
        guard let context, let entity else { return }
        let defaultName = String(localized: "COMMON_DEFAULT", defaultValue: "Default")

        voiceServerPresets = try SettingsPresetStore.fetch(VoiceServerPreset.self, from: context)
        selectedVoiceServerPresetID = bootstrapPresetStore(
            presets: &voiceServerPresets,
            appSettings: entity,
            selectionKeyPath: \.selectedVoiceServerPresetID
        ) {
            VoiceServerPreset(name: defaultName, serverAddress: entity.serverAddress)
        }
        applySelectedVoiceServerPresetToServerSettings()

        chatServerPresets = try SettingsPresetStore.fetch(ChatServerPreset.self, from: context)
        selectedChatServerPresetID = bootstrapPresetStore(
            presets: &chatServerPresets,
            appSettings: entity,
            selectionKeyPath: \.selectedChatServerPresetID
        ) {
            ChatServerPreset(name: defaultName, apiURL: entity.apiURL, selectedModel: entity.selectedModel)
        }
        applySelectedChatServerPresetToChatSettings()

        presets = try SettingsPresetStore.fetch(VoicePreset.self, from: context)
        selectedPresetID = bootstrapPresetStore(
            presets: &presets,
            appSettings: entity,
            selectionKeyPath: \.selectedPresetID
        ) {
            VoicePreset(name: defaultName, promptLang: SettingsDefaults.promptLang)
        }

        systemPromptPresets = try SettingsPresetStore.fetch(SystemPromptPreset.self, from: context)
        ensureDefaultSystemPromptPresetsForModesIfNeeded()
        ensureSystemPromptSelectionsAreValid()
    }

    func ensureDefaultSystemPromptPresetsForModesIfNeeded() {
        guard let context else { return }
        SystemPromptPresetStore.ensureDefaultsIfNeeded(
            presets: &systemPromptPresets,
            context: context,
            save: saveContext(label:)
        )
    }

    func ensureSystemPromptSelectionsAreValid() {
        guard context != nil, let e = entity else { return }
        guard let repair = SystemPromptPresetStore.repairedSelection(
            in: systemPromptPresets,
            selectedNormalID: selectedNormalSystemPromptPresetID,
            persistedNormalID: e.selectedNormalSystemPromptPresetID,
            selectedVoiceID: selectedVoiceSystemPromptPresetID,
            persistedVoiceID: e.selectedVoiceSystemPromptPresetID
        ) else {
            return
        }

        selectedNormalSystemPromptPresetID = repair.normalID
        selectedVoiceSystemPromptPresetID = repair.voiceID
        e.selectedNormalSystemPromptPresetID = repair.normalID
        e.selectedVoiceSystemPromptPresetID = repair.voiceID

        if repair.didRepairPersistedSelection {
            saveContext(label: "repair system prompt selections")
        }
    }

    private func bootstrapPresetStore<Preset: SettingsPresetModel>(
        presets: inout [Preset],
        appSettings: AppSettings,
        selectionKeyPath: ReferenceWritableKeyPath<AppSettings, UUID?>,
        makeDefault: () -> Preset
    ) -> UUID? {
        guard let context else { return nil }
        _ = SettingsPresetStore.ensureDefaultIfNeeded(
            presets: &presets,
            appSettings: appSettings,
            selectionKeyPath: selectionKeyPath,
            context: context,
            save: saveContext(label:),
            makeDefault: makeDefault
        )
        return SettingsPresetStore.validSelectionID(
            in: presets,
            appSettings: appSettings,
            selectionKeyPath: selectionKeyPath,
            save: saveContext(label:)
        ) ?? presets.first?.id
    }
}
