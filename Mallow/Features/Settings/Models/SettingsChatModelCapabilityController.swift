//
//  SettingsChatModelCapabilityController.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

@MainActor
struct SettingsChatModelCapabilityController {
    unowned let manager: SettingsManager

    private var apiURL: String { manager.chatSettings.apiURL }
    private var currentRequestStyle: ChatRequestStyle? { resolvedRequestStyle(for: apiURL) }

    func updateImageInputSupport(_ supportByModel: [String: Bool], for apiBaseURL: String) {
        manager.chatModelCapabilityStore.updateImageInputSupport(supportByModel, for: apiBaseURL)
    }

    func updateThinkingCapabilities(
        _ capabilitiesByModel: [String: ModelThinkingCapability],
        for apiBaseURL: String
    ) {
        manager.chatModelCapabilityStore.updateThinkingCapabilities(capabilitiesByModel, for: apiBaseURL)
    }

    func noteDetectedEndpoint(_ endpoint: ChatAPIEndpointCandidate, for apiBaseURL: String) {
        manager.chatModelCapabilityStore.noteDetectedProvider(
            endpoint.provider == .unknown ? .openAI : endpoint.provider,
            for: apiBaseURL
        )
        manager.chatModelCapabilityStore.noteDetectedRequestStyle(endpoint.style, for: apiBaseURL)
        manager.saveChatModelPreferences()
    }

    func detectedProvider(for apiBaseURL: String) -> ChatProvider? {
        manager.chatModelCapabilityStore.detectedProvider(for: apiBaseURL)
    }

    func detectedRequestStyle(for apiBaseURL: String) -> ChatRequestStyle? {
        manager.chatModelCapabilityStore.detectedRequestStyle(for: apiBaseURL)
    }

    func selectedChatAPIFormatPreference() -> ChatAPIFormatPreference {
        ChatServerPresetStore.apiFormatPreference(
            for: manager.selectedChatServerPresetID,
            in: manager.chatServerPresets
        )
    }

    func resolvedProvider(for apiBaseURL: String) -> ChatProvider? {
        manualChatAPIFormatPreference(for: apiBaseURL)?.providerHint
            ?? detectedProvider(for: apiBaseURL)
    }

    func resolvedRequestStyle(for apiBaseURL: String) -> ChatRequestStyle? {
        manualChatAPIFormatPreference(for: apiBaseURL)?.requestStyleHint
            ?? detectedRequestStyle(for: apiBaseURL)
    }

    func imageInputManualOverride(for modelIdentifier: String) -> Bool? {
        manager.chatModelCapabilityStore.imageInputManualOverride(
            for: modelIdentifier,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle
        )
    }

    func setImageInputManualOverride(_ enabled: Bool?, for modelIdentifier: String) {
        manager.chatModelCapabilityStore.setImageInputManualOverride(
            enabled,
            for: modelIdentifier,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle
        )
        manager.saveChatModelPreferences()
    }

    func isImageInputSupportUnknown(for modelIdentifier: String) -> Bool {
        manager.chatModelCapabilityStore.isImageInputSupportUnknown(for: modelIdentifier, apiBaseURL: apiURL)
    }

    func supportsImageInput(for modelIdentifier: String) -> Bool {
        manager.chatModelCapabilityStore.supportsImageInput(
            for: modelIdentifier,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle
        )
    }

    func thinkingCapability(for modelIdentifier: String) -> ModelThinkingCapability? {
        let trimmed = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return manager.chatModelCapabilityStore.thinkingCapability(
            for: trimmed,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle
        )
    }

    func isThinkingCapabilityUnknown(for modelIdentifier: String) -> Bool {
        manager.chatModelCapabilityStore.reportedThinkingCapability(for: modelIdentifier, apiBaseURL: apiURL)?.hasKnownOptions != true
    }

    func availableManualThinkingOptions(for modelIdentifier: String) -> [ModelThinkingOption] {
        guard currentRequestStyle != nil, isThinkingCapabilityUnknown(for: modelIdentifier) else { return [] }
        let reported = manager.chatModelCapabilityStore.reportedThinkingCapability(for: modelIdentifier, apiBaseURL: apiURL)
        return ChatModelCapabilityStore.manualThinkingOptions.filter {
            reported?.allowsDisabling != false || !$0.isDisabled
        }
    }

    func manualThinkingOptions(for modelIdentifier: String) -> [ModelThinkingOption] {
        let options = manager.chatModelCapabilityStore.manualThinkingOptions(
            for: modelIdentifier,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle
        ) ?? []
        let available = availableManualThinkingOptions(for: modelIdentifier)
        return options.filter { available.contains($0) }
    }

    func setManualThinkingOptions(_ options: [ModelThinkingOption], for modelIdentifier: String) {
        manager.chatModelCapabilityStore.setManualThinkingOptions(
            options,
            for: modelIdentifier,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle
        )
        manager.saveChatModelPreferences()
    }

    func selectedThinkingOption(for modelIdentifier: String? = nil) -> ModelThinkingOption? {
        let model = (modelIdentifier ?? manager.chatSettings.selectedModel).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let capability = thinkingCapability(for: model) else { return nil }
        return manager.chatModelCapabilityStore.selectedThinkingOption(
            for: model,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle,
            capability: capability
        )
    }

    func setSelectedThinkingOption(_ option: ModelThinkingOption?, for modelIdentifier: String? = nil) {
        let model = (modelIdentifier ?? manager.chatSettings.selectedModel).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let capability = thinkingCapability(for: model) else { return }
        manager.chatModelCapabilityStore.setSelectedThinkingOption(
            option,
            for: model,
            apiBaseURL: apiURL,
            requestStyle: currentRequestStyle,
            capability: capability
        )
        manager.saveChatModelPreferences()
    }

    private func manualChatAPIFormatPreference(for apiBaseURL: String) -> ChatAPIFormatPreference? {
        guard let preset = manager.selectedChatServerPreset else { return nil }
        let selectedBase = ChatAPIEndpointResolver.normalizedAPIBaseKey(preset.apiURL)
        let requestedBase = ChatAPIEndpointResolver.normalizedAPIBaseKey(apiBaseURL)
        guard selectedBase != nil, selectedBase == requestedBase else { return nil }
        let preference = selectedChatAPIFormatPreference()
        return preference == .automatic ? nil : preference
    }
}
