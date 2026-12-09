//
//  SettingsManager+StateAccess.swift
//  Mallow
//
//  Created by OpenAI Codex on 2026/06/14.
//

import Combine
import Foundation
import SwiftData

extension SettingsManager {
    var serverReachabilitySnapshot: ServerReachabilitySnapshot {
        ServerReachabilitySnapshot(
            chatBaseURL: chatSettings.apiURL,
            ttsBaseURL: serverSettings.serverAddress,
            requiresTTSNetworkService: voiceSettings.provider.requiresNetworkTTSService
        )
    }

    var ttsSettingsSnapshot: TTSSettingsSnapshot {
        TTSSettingsSnapshot(
            serverAddress: serverSettings.serverAddress,
            textLanguage: serverSettings.textLang,
            autoSplit: modelSettings.autoSplit,
            enableStreaming: voiceSettings.enableStreaming,
            referenceAudioPath: selectedPreset?.refAudioPath ?? "",
            promptText: selectedPreset?.promptText ?? "",
            promptLanguage: selectedPreset?.promptLang ?? "auto",
            provider: voiceSettings.provider,
            appleSpeechVoiceIdentifier: voiceSettings.appleSpeechVoiceIdentifier,
            personalVoiceIdentifier: voiceSettings.personalVoiceIdentifier
        )
    }

    var isChatModelReady: Bool {
        guard let catalog = readyChatModelCatalog,
              catalog.matches(settings: chatSettings, format: chatModelCapabilities.selectedChatAPIFormatPreference()) else {
            return false
        }
        return catalog.modelIDs.contains(chatSettings.selectedModel.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var activeAPIAdvancedSettings: APIAdvancedSettings {
        DeveloperRuntimeSettingsPolicy.apiAdvancedSettings(
            configured: apiAdvancedSettings,
            developerModeEnabled: developerModeEnabled
        )
    }

    var activeToolUseSettings: ToolUseSettings {
        DeveloperRuntimeSettingsPolicy.toolUseSettings(
            configured: toolUseSettings,
            developerModeEnabled: developerModeEnabled
        )
    }

    var chatModelCapabilityChanges: AnyPublisher<ChatModelCapabilityStore, Never> {
        $chatModelCapabilityStore.eraseToAnyPublisher()
    }

    var selectedVoiceServerPreset: VoiceServerPreset? {
        SettingsPresetStore.selected(in: voiceServerPresets, id: selectedVoiceServerPresetID)
    }

    var selectedChatServerPreset: ChatServerPreset? {
        SettingsPresetStore.selected(in: chatServerPresets, id: selectedChatServerPresetID)
    }

    var selectedPreset: VoicePreset? {
        SettingsPresetStore.selected(in: presets, id: selectedPresetID)
    }

    var selectedNormalSystemPromptPreset: SystemPromptPreset? {
        SettingsPresetStore.selected(in: systemPromptPresets, id: selectedNormalSystemPromptPresetID)
    }

    var selectedVoiceSystemPromptPreset: SystemPromptPreset? {
        SettingsPresetStore.selected(in: systemPromptPresets, id: selectedVoiceSystemPromptPresetID)
    }

    var normalSystemPromptPresets: [SystemPromptPreset] {
        SystemPromptPresetStore.normalPresets(from: systemPromptPresets)
    }

    var voiceSystemPromptPresets: [SystemPromptPreset] {
        SystemPromptPresetStore.voicePresets(from: systemPromptPresets)
    }

    var isApplyingPreset: Bool { presetApplyStatus.isApplying }
    var isRetryingPresetApply: Bool { presetApplyStatus.isRetrying }
    var presetApplyRetryAttempt: Int { presetApplyStatus.retryAttempt }
    var presetApplyRetryLastError: String? { presetApplyStatus.retryLastError }
    var lastApplyError: String? { presetApplyStatus.lastError }
    var lastPresetApplyAt: Date? { presetApplyStatus.lastAppliedAt }
    var lastPresetApplySucceeded: Bool { presetApplyStatus.lastSucceeded }

    var context: ModelContext? { persistence.context }
    var entity: AppSettings? { persistence.entity }
}

enum DeveloperRuntimeSettingsPolicy {
    static func apiAdvancedSettings(
        configured: APIAdvancedSettings,
        developerModeEnabled: Bool
    ) -> APIAdvancedSettings {
        developerModeEnabled ? configured : SettingsDefaults.apiAdvancedSettings
    }

    static func toolUseSettings(
        configured: ToolUseSettings,
        developerModeEnabled: Bool
    ) -> ToolUseSettings {
        developerModeEnabled
            ? configured
            : configured.resettingDeveloperRequestPolicyToDefaults()
    }
}
