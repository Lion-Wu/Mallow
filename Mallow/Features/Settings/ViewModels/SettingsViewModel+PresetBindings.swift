//
//  SettingsViewModel+PresetBindings.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

@MainActor
extension SettingsViewModel {
    // MARK: - Voice server presets

    func syncVoiceServerPresetFromManager() {
        performSynchronized {
            voiceServerPresetList = SettingsPresetStore.summaries(from: settingsManager.voiceServerPresets)
            selectedVoiceServerPresetID = settingsManager.selectedVoiceServerPresetID
            voiceServerPresetName = settingsManager.selectedVoiceServerPreset?.name ?? ""
        }
    }

    func addVoiceServerPreset() {
        guard commitVoiceServerEdits(), let preset = settingsManager.createVoiceServerPreset() else { return }
        settingsManager.selectVoiceServerPreset(preset.id)
        refreshFromSettingsManager()
        AppHaptics.trigger(.success)
    }

    func deleteSelectedVoiceServerPreset() {
        guard let id = settingsManager.selectedVoiceServerPresetID else { return }
        settingsManager.deleteVoiceServerPreset(id)
        refreshFromSettingsManager()
        AppHaptics.trigger(.warning)
    }

    // MARK: - Chat server presets

    func syncChatServerPresetFromManager() {
        performSynchronized {
            chatServerPresetList = SettingsPresetStore.summaries(from: settingsManager.chatServerPresets)
            selectedChatServerPresetID = settingsManager.selectedChatServerPresetID
            chatServerPresetName = settingsManager.selectedChatServerPreset?.name ?? ""
            selectedChatAPIFormatPreference = ChatServerPresetStore.apiFormatPreference(
                for: settingsManager.selectedChatServerPresetID,
                in: settingsManager.chatServerPresets
            )
        }
    }

    func addChatServerPreset() {
        changeChatServerPreset {
            guard let preset = await self.settingsManager.createChatServerPreset() else { return }
            await self.settingsManager.selectChatServerPreset(preset.id)
            AppHaptics.trigger(.success)
        }
    }

    func deleteSelectedChatServerPreset() {
        changeChatServerPreset(saveEdits: false) {
            guard let id = self.settingsManager.selectedChatServerPresetID else { return }
            await self.settingsManager.deleteChatServerPreset(id)
            AppHaptics.trigger(.warning)
        }
    }

    // MARK: - Voice presets

    func syncVoicePresetFromManager() {
        performSynchronized {
            presetList = SettingsPresetStore.summaries(from: settingsManager.presets)
            selectedPresetID = settingsManager.selectedPresetID
            let selected = settingsManager.selectedPreset
            presetName = selected?.name ?? ""
            presetRefAudioPath = selected?.refAudioPath ?? ""
            presetPromptText = selected?.promptText ?? ""
            presetPromptLang = selected?.promptLang ?? SettingsDefaults.promptLang
            presetGPTWeightsPath = selected?.gptWeightsPath ?? ""
            presetSoVITSWeightsPath = selected?.sovitsWeightsPath ?? ""
        }
    }

    func commitVoicePresetEdits() {
        guard !isSynchronizingFromManager else { return }
        guard hasCurrentEditingContext() else {
            refreshFromSettingsManager()
            return
        }
        guard let id = settingsManager.selectedPresetID else { return }
        settingsManager.updatePreset(
            id: id,
            name: presetName,
            refAudioPath: presetRefAudioPath,
            promptText: presetPromptText,
            promptLang: presetPromptLang,
            gptWeightsPath: presetGPTWeightsPath,
            sovitsWeightsPath: presetSoVITSWeightsPath
        )
        let summaries = SettingsPresetStore.summaries(from: settingsManager.presets)
        if presetList != summaries { presetList = summaries }
    }

    func addPreset() {
        commitVoicePresetEdits()
        guard let preset = settingsManager.createPreset() else { return }
        settingsManager.selectPreset(preset.id, apply: false)
        syncVoicePresetFromManager()
        AppHaptics.trigger(.success)
    }

    func deleteCurrentPreset() {
        guard let id = settingsManager.selectedPresetID else { return }
        settingsManager.deletePreset(id)
        syncVoicePresetFromManager()
        AppHaptics.trigger(.warning)
    }

    func applySelectedPresetNow() {
        commitVoicePresetEdits()
        AppHaptics.trigger(.selection)
        Task { await settingsManager.applySelectedPreset() }
    }

    // MARK: - System prompt presets

    func syncNormalSystemPromptFromManager() {
        performSynchronized {
            let normal = settingsManager.normalSystemPromptPresets
            normalSystemPromptPresetList = SettingsPresetStore.summaries(from: normal)
            selectedNormalSystemPromptPresetID = settingsManager.selectedNormalSystemPromptPresetID
            let selected = SettingsPresetStore.selected(in: normal, id: settingsManager.selectedNormalSystemPromptPresetID)
            normalSystemPromptPresetName = selected?.name ?? ""
            normalSystemPromptPrompt = selected?.normalPrompt ?? ""
        }
    }

    func syncVoiceSystemPromptFromManager() {
        performSynchronized {
            let voice = settingsManager.voiceSystemPromptPresets
            voiceSystemPromptPresetList = SettingsPresetStore.summaries(from: voice)
            selectedVoiceSystemPromptPresetID = settingsManager.selectedVoiceSystemPromptPresetID
            let selected = SettingsPresetStore.selected(in: voice, id: settingsManager.selectedVoiceSystemPromptPresetID)
            voiceSystemPromptPresetName = selected?.name ?? ""
            voiceSystemPromptPrompt = selected?.voicePrompt ?? ""
        }
    }

    func commitNormalSystemPromptEdits() {
        guard !isSynchronizingFromManager else { return }
        guard hasCurrentEditingContext() else {
            refreshFromSettingsManager()
            return
        }
        guard let id = settingsManager.selectedNormalSystemPromptPresetID else { return }
        settingsManager.updateNormalSystemPromptPreset(
            id: id,
            name: normalSystemPromptPresetName,
            prompt: normalSystemPromptPrompt
        )
        let summaries = SettingsPresetStore.summaries(from: settingsManager.normalSystemPromptPresets)
        if normalSystemPromptPresetList != summaries { normalSystemPromptPresetList = summaries }
    }

    func commitVoiceSystemPromptEdits() {
        guard !isSynchronizingFromManager else { return }
        guard hasCurrentEditingContext() else {
            refreshFromSettingsManager()
            return
        }
        guard let id = settingsManager.selectedVoiceSystemPromptPresetID else { return }
        settingsManager.updateVoiceSystemPromptPreset(
            id: id,
            name: voiceSystemPromptPresetName,
            prompt: voiceSystemPromptPrompt
        )
        let summaries = SettingsPresetStore.summaries(from: settingsManager.voiceSystemPromptPresets)
        if voiceSystemPromptPresetList != summaries { voiceSystemPromptPresetList = summaries }
    }

    func addNormalSystemPromptPreset() {
        commitNormalSystemPromptEdits()
        guard let preset = settingsManager.createNormalSystemPromptPreset() else { return }
        settingsManager.selectNormalSystemPromptPreset(preset.id)
        syncNormalSystemPromptFromManager()
        AppHaptics.trigger(.success)
    }

    func deleteSelectedNormalSystemPromptPreset() {
        guard let id = settingsManager.selectedNormalSystemPromptPresetID else { return }
        settingsManager.deleteSystemPromptPreset(id)
        syncNormalSystemPromptFromManager()
        syncVoiceSystemPromptFromManager()
        AppHaptics.trigger(.warning)
    }

    func addVoiceSystemPromptPreset() {
        commitVoiceSystemPromptEdits()
        guard let preset = settingsManager.createVoiceSystemPromptPreset() else { return }
        settingsManager.selectVoiceSystemPromptPreset(preset.id)
        syncVoiceSystemPromptFromManager()
        AppHaptics.trigger(.success)
    }

    func deleteSelectedVoiceSystemPromptPreset() {
        guard let id = settingsManager.selectedVoiceSystemPromptPresetID else { return }
        settingsManager.deleteSystemPromptPreset(id)
        syncNormalSystemPromptFromManager()
        syncVoiceSystemPromptFromManager()
        AppHaptics.trigger(.warning)
    }
}
