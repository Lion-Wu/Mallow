//
//  SettingsViewModel.swift
//  Mallow
//
//  Created by Lion Wu on 2024.10.09.
//

import Foundation
import Combine
import AVFoundation

struct AppleSpeechVoiceOption: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let language: String
    let localizedLanguage: String
    let quality: String
    let isPersonalVoice: Bool

    var displayName: String {
        let kind = isPersonalVoice
            ? NSLocalizedString("VOICE_PROVIDER_APPLE_PERSONAL", value: "Apple Personal Voice", comment: "Apple accessibility Personal Voice label")
            : quality
        return "\(name) — \(localizedLanguage) · \(kind)"
    }

    static func installedVoices(locale: Locale = .current) -> [AppleSpeechVoiceOption] {
        AVSpeechSynthesisVoice.speechVoices()
            .map { voice in
                AppleSpeechVoiceOption(
                    id: voice.identifier,
                    name: voice.name,
                    language: voice.language,
                    localizedLanguage: locale.localizedString(forIdentifier: voice.language) ?? voice.language,
                    quality: qualityName(for: voice.quality),
                    isPersonalVoice: voice.voiceTraits.contains(.isPersonalVoice)
                )
            }
            .sorted {
                if $0.isPersonalVoice != $1.isPersonalVoice {
                    return $0.isPersonalVoice
                }
                let languageComparison = $0.localizedLanguage.localizedStandardCompare($1.localizedLanguage)
                if languageComparison == .orderedSame {
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                return languageComparison == .orderedAscending
            }
    }

    private static func qualityName(for quality: AVSpeechSynthesisVoiceQuality) -> String {
        switch quality {
        case .premium:
            return NSLocalizedString("VOICE_QUALITY_PREMIUM", value: "Premium", comment: "Premium quality Apple speech voice")
        case .enhanced:
            return NSLocalizedString("THINKING_LEVEL_ENHANCED", value: "Enhanced", comment: "Enhanced quality Apple speech voice")
        default:
            return NSLocalizedString("VOICE_QUALITY_STANDARD", value: "Standard", comment: "Standard quality Apple speech voice")
        }
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    private var cancellables: Set<AnyCancellable> = []
    private var syncDepth = 0
    private var didSyncAfterStoreLoad = false
    private var editingContextID: ObjectIdentifier?
    private var editingChatServerPresetID: UUID?

    var isSynchronizingFromManager: Bool { syncDepth > 0 }

    func performSynchronized(_ body: () -> Void) {
        syncDepth += 1
        defer { syncDepth -= 1 }
        body()
    }

    // MARK: - Settings
    // Text entry is kept as a UI draft and committed on submit/focus loss/settings close.
    // This avoids synchronous SwiftData/Keychain work for every typed character.
    @Published var serverAddress = ""
    @Published var textLang = ""

    @Published var apiURL = ""
    @Published var selectedModel = "" {
        didSet {
            guard !isSynchronizingFromManager else { return }
            commitChatServerEdits()
        }
    }
    @Published var chatAPIKey = ""

    @Published var enableStreaming = true {
        didSet {
            guard !isSynchronizingFromManager else { return }
            saveVoiceSettings()
            if enableStreaming {
                // Force `cut0` when streaming is enabled.
                autoSplit = "cut0"
            }
        }
    }
    @Published var ttsProvider: TTSProvider = .gptSoVITS {
        didSet {
            guard !isSynchronizingFromManager else { return }
            saveVoiceSettings()
            if ttsProvider == .personalVoice {
                activatePersonalVoiceProvider()
            }
        }
    }
    @Published var appleSpeechVoiceIdentifier: String? {
        didSet {
            guard !isSynchronizingFromManager else { return }
            saveVoiceSettings()
        }
    }
    @Published var personalVoiceIdentifier: String? {
        didSet {
            guard !isSynchronizingFromManager else { return }
            saveVoiceSettings()
        }
    }
    @Published private(set) var availableAppleSpeechVoices: [AppleSpeechVoiceOption] = []
    @Published private(set) var personalVoiceAuthorizationStatus: AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus
    @Published private(set) var isRequestingPersonalVoiceAuthorization = false

    @Published var autoSplit = SettingsDefaults.autoSplit {
        didSet {
            guard !isSynchronizingFromManager else { return }
            settingsManager.updateModelSettings(
                modelId: settingsManager.modelSettings.modelId,
                language: settingsManager.modelSettings.language,
                autoSplit: autoSplit
            )
        }
    }
    @Published var hapticFeedbackEnabled = true {
        didSet {
            guard !isSynchronizingFromManager else { return }
            settingsManager.updateHapticFeedbackEnabled(hapticFeedbackEnabled)
        }
    }
    @Published var apiAdvancedSettings: APIAdvancedSettings = .defaults {
        didSet {
            guard !isSynchronizingFromManager else { return }
            settingsManager.updateAPIAdvancedSettings(apiAdvancedSettings)
        }
    }
    @Published var toolUseSettings: ToolUseSettings = .defaults {
        didSet {
            guard !isSynchronizingFromManager else { return }
            settingsManager.updateToolUseSettings(toolUseSettings)
        }
    }

    // MARK: - Model List (Networking)

    var availableModels: [String] { settingsManager.chatModelCatalogState.availableModels }
    var isLoadingModels: Bool { settingsManager.chatModelCatalogState.isLoadingModels }
    var isRetryingModels: Bool { settingsManager.chatModelCatalogState.isRetryingModels }
    var modelRetryAttempt: Int { settingsManager.chatModelCatalogState.modelRetryAttempt }
    var modelRetryLastError: String? { settingsManager.chatModelCatalogState.modelRetryLastError }
    var chatServerErrorMessage: String? { settingsManager.chatModelCatalogState.chatServerErrorMessage }
    var lastFetchedModelMetadata: [ModelInfo] { settingsManager.chatModelCatalogState.lastFetchedModelMetadata }
    var lastModelFetchEndpoint: ChatAPIEndpointCandidate? { settingsManager.chatModelCatalogState.lastModelFetchEndpoint }

    // MARK: - Preset bindings for the UI
    typealias PresetSummary = SettingsPresetSummary

    // Voice server presets
    @Published var voiceServerPresetList: [PresetSummary] = []
    @Published var selectedVoiceServerPresetID: UUID? {
        didSet {
            guard !isSynchronizingFromManager else { return }
            commitVoiceServerEdits()
            settingsManager.selectVoiceServerPreset(selectedVoiceServerPresetID)
            refreshFromSettingsManager()
        }
    }
    @Published var voiceServerPresetName = ""

    // Chat server presets
    @Published private(set) var isChangingChatServerPreset = false
    @Published var chatServerPresetList: [PresetSummary] = []
    @Published var selectedChatServerPresetID: UUID? {
        didSet {
            guard !isSynchronizingFromManager else { return }
            let id = selectedChatServerPresetID
            changeChatServerPreset {
                await self.settingsManager.selectChatServerPreset(id)
            }
        }
    }
    @Published var chatServerPresetName = ""
    @Published var selectedChatAPIFormatPreference: ChatAPIFormatPreference = .automatic {
        didSet {
            guard !isSynchronizingFromManager else { return }
            commitChatServerEdits()
        }
    }

    // Voice presets
    @Published var presetList: [PresetSummary] = []
    @Published var selectedPresetID: UUID? {
        didSet {
            guard !isSynchronizingFromManager else { return }
            commitVoicePresetEdits()
            settingsManager.selectPreset(selectedPresetID, apply: true)
            syncVoicePresetFromManager()
        }
    }
    @Published var presetName = ""
    @Published var presetRefAudioPath = ""
    @Published var presetPromptText = ""
    @Published var presetPromptLang = SettingsDefaults.promptLang
    @Published var presetGPTWeightsPath = ""
    @Published var presetSoVITSWeightsPath = ""

    // System prompt presets (normal / voice are separate)
    @Published var normalSystemPromptPresetList: [PresetSummary] = []
    @Published var selectedNormalSystemPromptPresetID: UUID? {
        didSet {
            guard !isSynchronizingFromManager else { return }
            commitNormalSystemPromptEdits()
            settingsManager.selectNormalSystemPromptPreset(selectedNormalSystemPromptPresetID)
            syncNormalSystemPromptFromManager()
        }
    }
    @Published var normalSystemPromptPresetName = ""
    @Published var normalSystemPromptPrompt = ""

    @Published var voiceSystemPromptPresetList: [PresetSummary] = []
    @Published var selectedVoiceSystemPromptPresetID: UUID? {
        didSet {
            guard !isSynchronizingFromManager else { return }
            commitVoiceSystemPromptEdits()
            settingsManager.selectVoiceSystemPromptPreset(selectedVoiceSystemPromptPresetID)
            syncVoiceSystemPromptFromManager()
        }
    }
    @Published var voiceSystemPromptPresetName = ""
    @Published var voiceSystemPromptPrompt = ""

    // MARK: - Dependency
    let settingsManager: SettingsManager
    private var voiceEnumerationTask: Task<Void, Never>?

    // MARK: - Init
    init(settingsManager: SettingsManager = .shared) {
        self.settingsManager = settingsManager
        self.personalVoiceAuthorizationStatus = AVSpeechSynthesizer.personalVoiceAuthorizationStatus

        refreshFromSettingsManager()
        bindModelCatalogUpdates()
        bindInitialStoreSync()
        bindAppleSpeechVoiceChanges()
    }

    // MARK: - Model capabilities

    var shouldShowUnknownModelImageInputToggle: Bool {
        let model = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSelectedModelCapabilityReady else { return false }
        return settingsManager.chatModelCapabilities.isImageInputSupportUnknown(for: model)
    }

    private var isSelectedModelCapabilityReady: Bool {
        settingsManager.isChatModelReady && !isLoadingModels &&
            selectedModel == settingsManager.chatSettings.selectedModel &&
            ChatAPIEndpointResolver.normalizedAPIBaseKey(apiURL) ==
                ChatAPIEndpointResolver.normalizedAPIBaseKey(settingsManager.chatSettings.apiURL)
    }

    var shouldShowUnknownModelThinkingOptions: Bool {
        isSelectedModelCapabilityReady &&
            settingsManager.chatModelCapabilities.isThinkingCapabilityUnknown(for: selectedModel)
    }

    var availableManualThinkingOptions: [ModelThinkingOption] {
        settingsManager.chatModelCapabilities.availableManualThinkingOptions(for: selectedModel)
    }

    var selectedManualThinkingOptions: [ModelThinkingOption] {
        settingsManager.chatModelCapabilities.manualThinkingOptions(for: selectedModel)
    }

    var selectedModelThinkingCapability: ModelThinkingCapability? {
        settingsManager.chatModelCapabilities.thinkingCapability(for: selectedModel)
    }

    var usesAnthropicFixedBudgetThinking: Bool {
        guard settingsManager.chatModelCapabilities.resolvedRequestStyle(for: settingsManager.chatSettings.apiURL) == .anthropicMessages else { return false }
        let modes = lastFetchedModelMetadata.first { $0.id == selectedModel }?
            .thinkingCapabilityHint(provider: .anthropic, requestStyle: .anthropicMessages)?
            .anthropicThinkingModes ?? []
        return modes.contains("enabled") || !modes.contains("adaptive")
    }

    func setManualThinkingOption(_ option: ModelThinkingOption, enabled: Bool) {
        var options = selectedManualThinkingOptions.filter { $0 != option }
        if enabled { options.append(option) }
        options = availableManualThinkingOptions.filter { options.contains($0) }
        settingsManager.chatModelCapabilities.setManualThinkingOptions(options, for: selectedModel)
        objectWillChange.send()
    }

    var isSelectedUnknownModelImageInputEnabled: Bool {
        let model = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return false }
        return settingsManager.chatModelCapabilities.imageInputManualOverride(for: model) == true
    }

    func setSelectedUnknownModelImageInputEnabled(_ enabled: Bool) {
        let model = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return }
        settingsManager.chatModelCapabilities.setImageInputManualOverride(enabled, for: model)
        objectWillChange.send()
    }

    // MARK: - OpenAI Responses stateful endpoints

    var openAIResponsesStatefulEndpoint: ChatAPIEndpointCandidate? {
        let trimmedAPIURL = apiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAPIURL.isEmpty else { return nil }
        let providerHint = selectedChatAPIFormatPreference.providerHint
            ?? settingsManager.chatModelCapabilities.detectedProvider(for: trimmedAPIURL)
            ?? ChatAPIEndpointResolver.officialProviderHint(for: trimmedAPIURL)
        let styleHint = selectedChatAPIFormatPreference.requestStyleHint
            ?? settingsManager.chatModelCapabilities.detectedRequestStyle(for: trimmedAPIURL)
        return DefaultChatEndpointResolver()
            .streamingCandidates(for: trimmedAPIURL, providerHint: providerHint, styleHint: styleHint)
            .first(where: ToolUseSettings.supportsProviderContinuationIDPreference)
    }

    var currentOpenAIResponsesStatefulEndpointURL: String? {
        openAIResponsesStatefulEndpoint.flatMap(ToolUseSettings.providerContinuationIDPreferenceKey(for:))
    }

    var isCurrentOpenAIResponsesStatefulEndpointEnabled: Bool {
        openAIResponsesStatefulEndpoint.map { toolUseSettings.isOpenAIResponsesStatefulChatEnabled(for: $0) } ?? false
    }

    var openAIResponsesStatefulEndpointURLs: [String] {
        ToolUseSettings.normalizedOpenAIResponsesStatefulEndpointURLs(toolUseSettings.openAIResponsesStatefulEndpointURLs)
    }

    func enableStatefulChatForCurrentOpenAIResponsesEndpoint() {
        guard let endpoint = openAIResponsesStatefulEndpoint else { return }
        var next = toolUseSettings
        next.enableOpenAIResponsesStatefulChat(for: endpoint)
        toolUseSettings = next
    }

    func removeOpenAIResponsesStatefulEndpointURL(_ endpointURL: String) {
        var next = toolUseSettings
        next.removeOpenAIResponsesStatefulEndpointURL(endpointURL)
        toolUseSettings = next
    }

    // MARK: - Networking (List Models)

    func fetchAvailableModels() {
        settingsManager.enqueueChatServerEdit {
            guard await self.saveChatServerEdits() else { return }
            self.settingsManager.fetchAvailableChatModels(forceRefresh: true)
        }
    }

    private func bindModelCatalogUpdates() {
        settingsManager.$chatModelCatalogState
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        settingsManager.$chatSettings
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let settings = self.settingsManager.chatSettings
                guard ChatAPIEndpointResolver.normalizedAPIBaseKey(self.apiURL) == ChatAPIEndpointResolver.normalizedAPIBaseKey(settings.apiURL),
                      self.chatAPIKey.trimmingCharacters(in: .whitespacesAndNewlines) == settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                self.performSynchronized {
                    self.selectedModel = settings.selectedModel
                }
            }
            .store(in: &cancellables)
    }

    func refreshFromSettingsManager() {
        if !hasCurrentEditingContext() { isChangingChatServerPreset = false }
        editingContextID = settingsManager.context.map(ObjectIdentifier.init)
        editingChatServerPresetID = settingsManager.selectedChatServerPresetID
        let s = settingsManager.serverSettings
        let c = settingsManager.chatSettings
        let v = settingsManager.voiceSettings

        performSynchronized {
            serverAddress = s.serverAddress
            textLang = s.textLang

            apiURL = c.apiURL
            selectedModel = c.selectedModel
            chatAPIKey = c.apiKey

            enableStreaming = v.enableStreaming
            ttsProvider = v.provider
            appleSpeechVoiceIdentifier = v.appleSpeechVoiceIdentifier
            personalVoiceIdentifier = v.personalVoiceIdentifier
            hapticFeedbackEnabled = settingsManager.hapticFeedbackEnabled
            apiAdvancedSettings = settingsManager.apiAdvancedSettings
            toolUseSettings = settingsManager.toolUseSettings
            autoSplit = settingsManager.modelSettings.autoSplit

            syncVoiceServerPresetFromManager()
            syncChatServerPresetFromManager()
            syncVoicePresetFromManager()
            syncNormalSystemPromptFromManager()
            syncVoiceSystemPromptFromManager()
        }

        refreshAvailableAppleSpeechVoices()
    }

    private func bindInitialStoreSync() {
        settingsManager.$presets
            .receive(on: RunLoop.main)
            .sink { [weak self] presets in
                guard let self, !self.didSyncAfterStoreLoad, !presets.isEmpty else { return }
                self.didSyncAfterStoreLoad = true
                self.refreshFromSettingsManager()
            }
            .store(in: &cancellables)
        settingsManager.$storeReloadRevision
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.didSyncAfterStoreLoad = true
                self.refreshFromSettingsManager()
            }
            .store(in: &cancellables)
    }

    private func bindAppleSpeechVoiceChanges() {
        NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshAvailableAppleSpeechVoices()
            }
            .store(in: &cancellables)
    }

    // MARK: - Apple Speech & Personal Voice

    func refreshAvailableAppleSpeechVoices() {
        personalVoiceAuthorizationStatus = AVSpeechSynthesizer.personalVoiceAuthorizationStatus
        voiceEnumerationTask?.cancel()
        let locale = Locale.current
        voiceEnumerationTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let voices = await Task.detached(priority: .utility) {
                AppleSpeechVoiceOption.installedVoices(locale: locale)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.voiceEnumerationTask = nil
            if self.availableAppleSpeechVoices != voices {
                self.availableAppleSpeechVoices = voices
            }
            self.ensurePersonalVoiceSelection()
        }
    }

    var availableSystemVoices: [AppleSpeechVoiceOption] {
        availableAppleSpeechVoices.filter { !$0.isPersonalVoice }
    }

    var availablePersonalVoices: [AppleSpeechVoiceOption] {
        availableAppleSpeechVoices.filter(\.isPersonalVoice)
    }

    private func activatePersonalVoiceProvider() {
        refreshAvailableAppleSpeechVoices()
        guard personalVoiceAuthorizationStatus == .notDetermined else { return }
        requestPersonalVoiceAuthorization()
    }

    private func requestPersonalVoiceAuthorization() {
        guard ttsProvider == .personalVoice,
              !isRequestingPersonalVoiceAuthorization else { return }
        isRequestingPersonalVoiceAuthorization = true

        Task { [weak self] in
            let status = await AVSpeechSynthesizer.requestPersonalVoiceAuthorization()
            guard let self else { return }
            personalVoiceAuthorizationStatus = status
            isRequestingPersonalVoiceAuthorization = false
            refreshAvailableAppleSpeechVoices()
        }
    }

    private func ensurePersonalVoiceSelection() {
        guard ttsProvider == .personalVoice,
              personalVoiceAuthorizationStatus == .authorized else {
            return
        }
        if let personalVoiceIdentifier,
           availablePersonalVoices.contains(where: { $0.id == personalVoiceIdentifier }) {
            return
        }
        personalVoiceIdentifier = availablePersonalVoices.first?.id
    }

    // MARK: - Persist settings

    func hasCurrentEditingContext() -> Bool {
        editingContextID == settingsManager.context.map(ObjectIdentifier.init)
    }

    @discardableResult
    func commitVoiceServerEdits() -> Bool {
        guard !isSynchronizingFromManager else { return true }
        guard hasCurrentEditingContext() else {
            refreshFromSettingsManager()
            return false
        }
        let didCommit = settingsManager.commitSelectedVoiceServerSettings(
            name: voiceServerPresetName,
            serverAddress: serverAddress,
            textLang: textLang
        )
        guard didCommit else {
            refreshFromSettingsManager()
            return false
        }
        let presets = SettingsPresetStore.summaries(from: settingsManager.voiceServerPresets)
        if voiceServerPresetList != presets { voiceServerPresetList = presets }
        return true
    }

    func commitChatServerEdits() {
        guard !isSynchronizingFromManager, !isChangingChatServerPreset else { return }
        settingsManager.enqueueChatServerEdit { _ = await self.saveChatServerEdits() }
    }

    func changeChatServerPreset(saveEdits: Bool = true, _ change: @escaping @MainActor () async -> Void) {
        guard !isChangingChatServerPreset else { return }
        isChangingChatServerPreset = true
        settingsManager.enqueueChatServerEdit {
            defer {
                self.refreshFromSettingsManager()
                self.isChangingChatServerPreset = false
            }
            guard self.editingChatServerPresetID == self.settingsManager.selectedChatServerPresetID else { return }
            if saveEdits, !(await self.saveChatServerEdits()) { return }
            await change()
        }
    }

    private func saveChatServerEdits() async -> Bool {
        guard hasCurrentEditingContext(), editingChatServerPresetID == settingsManager.selectedChatServerPresetID else {
            refreshFromSettingsManager()
            return false
        }
        let didCommit = await settingsManager.commitSelectedChatServerSettings(
            name: chatServerPresetName,
            apiURL: apiURL,
            selectedModel: selectedModel,
            apiKey: chatAPIKey,
            apiFormatPreference: selectedChatAPIFormatPreference
        )
        guard didCommit else {
            refreshFromSettingsManager()
            return false
        }
        let presets = SettingsPresetStore.summaries(from: settingsManager.chatServerPresets)
        if chatServerPresetList != presets { chatServerPresetList = presets }
        return true
    }

    func commitPendingEdits() {
        guard hasCurrentEditingContext() else {
            refreshFromSettingsManager()
            return
        }
        commitChatServerEdits()
        commitVoiceServerEdits()
        commitVoicePresetEdits()
        commitNormalSystemPromptEdits()
        commitVoiceSystemPromptEdits()
    }

    func resetDeveloperSettingsToDefaults() {
        performSynchronized {
            apiAdvancedSettings = .defaults
            toolUseSettings = toolUseSettings.resettingDeveloperRequestPolicyToDefaults()
        }
        settingsManager.resetDeveloperSettingsToDefaults()
    }

    private func saveVoiceSettings() {
        settingsManager.updateVoiceSettings(
            enableStreaming: enableStreaming,
            provider: ttsProvider,
            appleSpeechVoiceIdentifier: appleSpeechVoiceIdentifier,
            personalVoiceIdentifier: personalVoiceIdentifier
        )
    }
}
