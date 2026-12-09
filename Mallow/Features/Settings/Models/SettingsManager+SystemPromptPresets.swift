//
//  SettingsManager+SystemPromptPresets.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation

extension SettingsManager {
    func createNormalSystemPromptPreset(name: String = String(localized: "PROMPT_PRESET_TITLE_NEW", defaultValue: "New Prompt Preset")) -> SystemPromptPreset? {
        createSystemPromptPreset(mode: SystemPromptPresetStore.normalMode, name: name)
    }

    func createVoiceSystemPromptPreset(name: String = String(localized: "PROMPT_PRESET_TITLE_NEW", defaultValue: "New Prompt Preset")) -> SystemPromptPreset? {
        createSystemPromptPreset(mode: SystemPromptPresetStore.voiceMode, name: name)
    }

    func deleteSystemPromptPreset(_ id: UUID) {
        guard let context else { return }
        if SettingsPresetStore.delete(
            id: id,
            from: systemPromptPresets,
            context: context,
            save: saveContext(label:)
        ) {
            systemPromptPresets.removeAll { $0.id == id }
            ensureDefaultSystemPromptPresetsForModesIfNeeded()
            ensureSystemPromptSelectionsAreValid()
        }
    }

    func updateNormalSystemPromptPreset(
        id: UUID,
        name: String? = nil,
        prompt: String? = nil
    ) {
        guard context != nil else { return }
        if SystemPromptPresetStore.updateNormalPreset(
            id: id,
            name: name,
            prompt: prompt,
            in: systemPromptPresets,
            save: saveContext(label:)
        ) {
            systemPromptPresets = systemPromptPresets.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func updateVoiceSystemPromptPreset(
        id: UUID,
        name: String? = nil,
        prompt: String? = nil
    ) {
        guard context != nil else { return }
        if SystemPromptPresetStore.updateVoicePreset(
            id: id,
            name: name,
            prompt: prompt,
            in: systemPromptPresets,
            save: saveContext(label:)
        ) {
            systemPromptPresets = systemPromptPresets.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func selectNormalSystemPromptPreset(_ id: UUID?) {
        guard context != nil, let e = entity else { return }
        SettingsPresetStore.select(
            id: id,
            selectedID: &selectedNormalSystemPromptPresetID,
            appSettings: e,
            selectionKeyPath: \.selectedNormalSystemPromptPresetID,
            save: saveContext(label:)
        )
    }

    func selectVoiceSystemPromptPreset(_ id: UUID?) {
        guard context != nil, let e = entity else { return }
        SettingsPresetStore.select(
            id: id,
            selectedID: &selectedVoiceSystemPromptPresetID,
            appSettings: e,
            selectionKeyPath: \.selectedVoiceSystemPromptPresetID,
            save: saveContext(label:)
        )
    }

    private func createSystemPromptPreset(mode: String, name: String) -> SystemPromptPreset? {
        guard let context else { return nil }
        let preset = SystemPromptPresetStore.create(
            mode: mode,
            name: name,
            context: context,
            save: saveContext(label:)
        )
        systemPromptPresets = (systemPromptPresets + [preset]).sorted { $0.updatedAt > $1.updatedAt }
        return preset
    }
}
