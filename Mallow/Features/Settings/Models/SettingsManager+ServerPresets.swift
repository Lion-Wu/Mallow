//
//  SettingsManager+ServerPresets.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation

extension SettingsManager {
    func updateChatSettings(apiURL: String, selectedModel: String) {
        do {
            try persistChatServerSettings(
                name: selectedChatServerPreset?.name ?? "",
                settings: ChatSettings(apiURL: apiURL, selectedModel: selectedModel, apiKey: chatSettings.apiKey),
                apiFormatPreference: chatModelCapabilities.selectedChatAPIFormatPreference()
            )
        } catch {
            reportSettingsWriteFailure(error)
        }
    }

    /// Commits the complete selected voice-server draft as one transaction.
    /// Text fields stay local to the settings UI until this boundary is crossed.
    @discardableResult
    func commitSelectedVoiceServerSettings(
        name: String,
        serverAddress: String,
        textLang: String
    ) -> Bool {
        let nextSettings = ServerSettings(serverAddress: serverAddress, textLang: textLang)
        let settingsChanged = nextSettings != serverSettings
        let selectedPreset = selectedVoiceServerPreset
        let presetChanged = selectedPreset.map {
            $0.name != name || $0.serverAddress != serverAddress
        } ?? false

        guard settingsChanged || presetChanged else { return true }

        guard let entity, context != nil else {
            if settingsChanged { serverSettings = nextSettings }
            return true
        }

        if presetChanged, let selectedPreset {
            selectedPreset.name = name
            selectedPreset.serverAddress = serverAddress
            selectedPreset.updatedAt = Date()
        }

        var persistentStateChanged = presetChanged
        if entity.serverAddress != serverAddress {
            entity.serverAddress = serverAddress
            persistentStateChanged = true
        }
        if entity.textLang != textLang {
            entity.textLang = textLang
            persistentStateChanged = true
        }

        if persistentStateChanged {
            do {
                try persistence.saveContextOrThrow(label: "commit voice server settings")
            } catch {
                persistence.rollbackPendingChanges()
                reportSettingsWriteFailure(error)
                return false
            }
        }
        if settingsChanged { serverSettings = nextSettings }
        if presetChanged {
            voiceServerPresets = voiceServerPresets.sorted { $0.updatedAt > $1.updatedAt }
        }
        return true
    }

    /// Commits URL, model, key and selected-preset metadata together. The AppSettings
    /// row and selected SwiftData preset share a single context save.
    @discardableResult
    func commitSelectedChatServerSettings(
        name: String,
        apiURL: String,
        selectedModel: String,
        apiKey: String,
        apiFormatPreference: ChatAPIFormatPreference
    ) async -> Bool {
        let nextSettings = ChatSettings(
            apiURL: apiURL,
            selectedModel: selectedModel,
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let id = selectedChatServerPresetID
        var rollbackKey: String?
        if nextSettings.apiKey != chatSettings.apiKey, let context, entity != nil {
            let change = await chatAPIKeyStore.replace(nextSettings.apiKey, for: id)
            guard self.context === context else { return false }
            if let failure = change.result.failure {
                reportSettingsWriteFailure(failure)
                return false
            }
            if change.result.didUpdate { rollbackKey = change.previous }
        }
        do {
            try persistChatServerSettings(name: name, settings: nextSettings, apiFormatPreference: apiFormatPreference)
            return true
        } catch {
            if let rollbackKey, let failure = await chatAPIKeyStore.write(rollbackKey, for: id).failure {
                print("Failed to restore the previous API key after a settings transaction error: \(failure.localizedDescription)")
            }
            reportSettingsWriteFailure(error)
            return false
        }
    }

    private func persistChatServerSettings(
        name: String,
        settings nextSettings: ChatSettings,
        apiFormatPreference: ChatAPIFormatPreference
    ) throws {
        let apiURL = nextSettings.apiURL
        let selectedModel = nextSettings.selectedModel
        let settingsChanged = nextSettings != chatSettings
        let keyChanged = nextSettings.apiKey != chatSettings.apiKey
        let nextFormatRaw = apiFormatPreference == .automatic ? nil : apiFormatPreference.rawValue
        let selectedPreset = selectedChatServerPreset
        let presetChanged = selectedPreset.map {
            $0.name != name
                || $0.apiURL != apiURL
                || $0.selectedModel != selectedModel
                || $0.apiFormatPreferenceRaw != nextFormatRaw
                || keyChanged
        } ?? false

        guard settingsChanged || presetChanged else { return }
        guard let entity, context != nil else {
            if settingsChanged { chatSettings = nextSettings }
            return
        }

        if presetChanged, let selectedPreset {
            selectedPreset.name = name
            selectedPreset.apiURL = apiURL
            selectedPreset.selectedModel = selectedModel
            selectedPreset.apiFormatPreferenceRaw = nextFormatRaw
            selectedPreset.updatedAt = Date()
        }

        var persistentStateChanged = presetChanged
        if entity.apiURL != apiURL {
            entity.apiURL = apiURL
            persistentStateChanged = true
        }
        if entity.selectedModel != selectedModel {
            entity.selectedModel = selectedModel
            persistentStateChanged = true
        }

        if persistentStateChanged {
            do {
                try persistence.saveContextOrThrow(label: "commit chat server settings")
            } catch {
                persistence.rollbackPendingChanges()
                throw error
            }
        }

        // Publish only after both persistent stores accepted the transaction.
        if settingsChanged { chatSettings = nextSettings }
        if presetChanged {
            chatServerPresets = chatServerPresets.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func createVoiceServerPreset(name: String = String(localized: "PRESET_TITLE_NEW", defaultValue: "New Preset")) -> VoiceServerPreset? {
        guard let context else { return nil }
        let preset = SettingsPresetStore.insert(
            VoiceServerPreset(name: name, serverAddress: serverSettings.serverAddress),
            context: context,
            save: saveContext(label:)
        )
        voiceServerPresets = (voiceServerPresets + [preset]).sorted { $0.updatedAt > $1.updatedAt }
        return preset
    }

    func deleteVoiceServerPreset(_ id: UUID) {
        guard let context else { return }
        let previousSelectedID = selectedVoiceServerPresetID
        guard SettingsPresetStore.delete(
            id: id,
            from: voiceServerPresets,
            selectedID: &selectedVoiceServerPresetID,
            appSettings: entity,
            selectionKeyPath: \.selectedVoiceServerPresetID,
            context: context,
            save: { _ in }
        ) else { return }

        let remainingPresets = voiceServerPresets.filter { $0.id != id }
        var nextSettings = serverSettings
        if previousSelectedID == id, let entity,
           let preset = SettingsPresetStore.selected(in: remainingPresets, id: selectedVoiceServerPresetID) {
            nextSettings = ServerSettings(serverAddress: preset.serverAddress, textLang: serverSettings.textLang)
            if nextSettings != serverSettings {
                entity.serverAddress = nextSettings.serverAddress
                entity.textLang = nextSettings.textLang
            }
        }

        do {
            try persistence.saveContextOrThrow(label: "delete voice server preset")
        } catch {
            persistence.rollbackPendingChanges()
            selectedVoiceServerPresetID = previousSelectedID
            reportSettingsWriteFailure(error)
            return
        }

        voiceServerPresets = remainingPresets
        if nextSettings != serverSettings { serverSettings = nextSettings }
    }

    func selectVoiceServerPreset(_ id: UUID?) {
        guard context != nil, let entity else { return }
        guard selectedVoiceServerPresetID != id else { return }
        selectedVoiceServerPresetID = id
        entity.selectedVoiceServerPresetID = id
        if let preset = SettingsPresetStore.selected(in: voiceServerPresets, id: id) {
            let nextSettings = ServerSettings(serverAddress: preset.serverAddress, textLang: serverSettings.textLang)
            if nextSettings != serverSettings {
                serverSettings = nextSettings
                entity.serverAddress = nextSettings.serverAddress
                entity.textLang = nextSettings.textLang
            }
        }
        saveContext(label: "select voice server preset")
    }

    func createChatServerPreset(name: String = String(localized: "PRESET_TITLE_NEW", defaultValue: "New Preset")) async -> ChatServerPreset? {
        guard let context else { return nil }
        let format = chatModelCapabilities.selectedChatAPIFormatPreference()
        let preset = ChatServerPreset(
            name: name,
            apiURL: chatSettings.apiURL,
            selectedModel: chatSettings.selectedModel,
            apiFormatPreferenceRaw: format == .automatic ? nil : format.rawValue
        )

        let keyWriteResult: ChatAPIKeyStore.WriteResult
        if chatSettings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keyWriteResult = .unchanged
        } else {
            keyWriteResult = await chatAPIKeyStore.write(chatSettings.apiKey, for: preset.id)
            guard self.context === context else { return nil }
        }
        if let failure = keyWriteResult.failure {
            reportSettingsWriteFailure(failure)
            return nil
        }

        context.insert(preset)
        do {
            try persistence.saveContextOrThrow(label: "create chat server preset")
        } catch {
            persistence.rollbackPendingChanges()
            if keyWriteResult.didUpdate,
               let cleanupFailure = await chatAPIKeyStore.write("", for: preset.id).failure {
                print("Failed to remove an API key after preset creation was rolled back: \(cleanupFailure.localizedDescription)")
            }
            reportSettingsWriteFailure(error)
            return nil
        }

        chatServerPresets = (chatServerPresets + [preset]).sorted { $0.updatedAt > $1.updatedAt }
        return preset
    }

    func deleteChatServerPreset(_ id: UUID) async {
        guard let context, let target = chatServerPresets.first(where: { $0.id == id }) else { return }
        let previousSelectedID = selectedChatServerPresetID
        let remainingPresets = chatServerPresets.filter { $0.id != id }
        let replacement = previousSelectedID == id ? remainingPresets.first : nil
        let replacementKey = await chatAPIKeyStore.load(for: replacement?.id)
        guard self.context === context else { return }
        let change = await chatAPIKeyStore.replace("", for: id)
        guard self.context === context else { return }
        if let failure = change.result.failure {
            reportSettingsWriteFailure(failure)
            return
        }

        context.delete(target)
        var nextSettings = chatSettings
        if previousSelectedID == id {
            entity?.selectedChatServerPresetID = replacement?.id
            if let replacement {
                nextSettings = chatSettings(for: replacement, apiKey: replacementKey)
                entity?.apiURL = nextSettings.apiURL
                entity?.selectedModel = nextSettings.selectedModel
            }
        }

        do {
            try persistence.saveContextOrThrow(label: "delete chat server preset")
        } catch {
            persistence.rollbackPendingChanges()
            if change.result.didUpdate,
               let restoreFailure = await chatAPIKeyStore.write(change.previous, for: id).failure {
                print("Failed to restore an API key after preset deletion was rolled back: \(restoreFailure.localizedDescription)")
            }
            reportSettingsWriteFailure(error)
            return
        }

        if previousSelectedID == id { selectedChatServerPresetID = replacement?.id }
        chatServerPresets = remainingPresets
        if nextSettings != chatSettings { chatSettings = nextSettings }
    }

    func selectChatServerPreset(_ id: UUID?) async {
        guard let context, let entity, selectedChatServerPresetID != id else { return }
        let apiKey = await chatAPIKeyStore.load(for: id)
        guard self.context === context else { return }
        selectedChatServerPresetID = id
        entity.selectedChatServerPresetID = id
        if let preset = SettingsPresetStore.selected(in: chatServerPresets, id: id) {
            let nextSettings = chatSettings(for: preset, apiKey: apiKey)
            if nextSettings != chatSettings {
                chatSettings = nextSettings
                entity.apiURL = nextSettings.apiURL
                entity.selectedModel = nextSettings.selectedModel
            }
        }
        saveContext(label: "select chat server preset")
    }

    func applySelectedChatServerPresetToChatSettings() {
        guard let preset = selectedChatServerPreset else { return }
        let nextSettings = chatSettings(for: preset, apiKey: chatSettings.apiKey)
        guard nextSettings != chatSettings else { return }
        chatSettings = nextSettings
        saveChatSettings(nextSettings)
    }

    func applySelectedVoiceServerPresetToServerSettings() {
        guard let preset = selectedVoiceServerPreset else { return }
        let nextSettings = ServerSettings(serverAddress: preset.serverAddress, textLang: serverSettings.textLang)
        guard nextSettings != serverSettings else { return }
        serverSettings = nextSettings
        saveServerSettings(nextSettings)
    }

    private func chatSettings(for preset: ChatServerPreset, apiKey: String) -> ChatSettings {
        ChatSettings(
            apiURL: preset.apiURL,
            selectedModel: preset.selectedModel,
            apiKey: apiKey
        )
    }
}
