//
//  SettingsManager.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.29.
//

import Foundation
import SwiftData

enum SettingsDefaults {
    static let serverAddress = "http://localhost:9880"
    static let textLang = "auto"
    static let promptLang = "auto"
    static let modelLanguage = "auto"
    static let autoSplit = "cut0"
    static let apiURL = "http://localhost:1234"
    static let enableStreaming = true
    static let developerModeEnabled = false
    static let hapticFeedbackEnabled = true
    static let apiAdvancedSettings = APIAdvancedSettings.defaults
}

struct ChatModelCatalogReadiness: Equatable {
    let apiURL: String
    let apiKey: String
    let formatPreference: ChatAPIFormatPreference
    let modelIDs: [String]

    func matches(settings: ChatSettings, format: ChatAPIFormatPreference) -> Bool {
        ChatAPIEndpointResolver.normalizedAPIBaseKey(apiURL) == ChatAPIEndpointResolver.normalizedAPIBaseKey(settings.apiURL)
            && apiKey.trimmingCharacters(in: .whitespacesAndNewlines) == settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            && formatPreference == format
    }
}

struct SettingsWriteFailure: Identifiable {
    let id = UUID()
    let message: String
}

struct PendingStoredPreferences {
    var developerModeEnabled: Bool?
    var hapticFeedbackEnabled: Bool?
    var apiAdvancedSettings: APIAdvancedSettings?
    var toolUseSettings: ToolUseSettings?
}

// MARK: - Settings Manager (SwiftData-backed)

@MainActor
final class SettingsManager: ObservableObject {
    static let shared = SettingsManager()

    // Global settings state.
    @Published var serverSettings: ServerSettings
    @Published var modelSettings: ModelSettings
    @Published var chatSettings: ChatSettings
    @Published var chatModelCapabilityStore: ChatModelCapabilityStore
    @Published var readyChatModelCatalog: ChatModelCatalogReadiness?
    @Published var chatModelCatalogState: SettingsModelCatalogState = .empty
    @Published var voiceSettings: VoiceSettings
    @Published var developerModeEnabled: Bool
    @Published var hapticFeedbackEnabled: Bool
    @Published var apiAdvancedSettings: APIAdvancedSettings
    @Published var toolUseSettings: ToolUseSettings
    @Published private(set) var settingsWriteFailure: SettingsWriteFailure?

    var chatModelCapabilities: SettingsChatModelCapabilityController {
        SettingsChatModelCapabilityController(manager: self)
    }

    // Voice server preset list and selection state.
    @Published var voiceServerPresets: [VoiceServerPreset] = []
    @Published var selectedVoiceServerPresetID: UUID?

    // Chat server preset list and selection state.
    @Published var chatServerPresets: [ChatServerPreset] = []
    @Published var selectedChatServerPresetID: UUID?

    // Preset list and selection state.
    @Published var presets: [VoicePreset] = []
    @Published var selectedPresetID: UUID?

    // System prompt preset list and selection state.
    @Published var systemPromptPresets: [SystemPromptPreset] = []
    @Published var selectedNormalSystemPromptPresetID: UUID?
    @Published var selectedVoiceSystemPromptPresetID: UUID?

    @Published var presetApplyStatus: TTSPresetApplyStatus = .idle
    @Published var storeReloadRevision: UInt64 = 0

    let persistence = SettingsPersistenceController()
    var pendingPreferences = PendingStoredPreferences()
    let chatAPIKeyStore: ChatAPIKeyStore
    private(set) var pendingChatServerEdit: Task<Void, Never>?
    private var chatServerEditCount = 0

    let modelCatalogController = SettingsModelCatalogController(noticePublisher: AppErrorCenter.shared)
    let presetApplyController = SettingsPresetApplyController()
    var onPersistentStoreReadFailure: ((Error) -> Void)?
    var isCoalescingPersistenceWrites = false

    init(chatAPIKeyStore: ChatAPIKeyStore = ChatAPIKeyStore()) {
        self.chatAPIKeyStore = chatAPIKeyStore
        // Initialise with defaults until `attach(context:)` loads persisted data.
        self.serverSettings = ServerSettings(
            serverAddress: SettingsDefaults.serverAddress,
            textLang: SettingsDefaults.textLang
        )
        self.modelSettings = ModelSettings(modelId: "", language: SettingsDefaults.modelLanguage, autoSplit: SettingsDefaults.autoSplit)
        self.chatSettings = ChatSettings(apiURL: SettingsDefaults.apiURL, selectedModel: "", apiKey: "")
        self.chatModelCapabilityStore = ChatModelCapabilityStore()
        self.voiceSettings = VoiceSettings(
            enableStreaming: SettingsDefaults.enableStreaming,
            provider: .gptSoVITS,
            appleSpeechVoiceIdentifier: nil,
            personalVoiceIdentifier: nil
        )
        self.developerModeEnabled = SettingsDefaults.developerModeEnabled
        self.hapticFeedbackEnabled = SettingsDefaults.hapticFeedbackEnabled
        self.apiAdvancedSettings = SettingsDefaults.apiAdvancedSettings
        self.toolUseSettings = ToolUseSettings.defaults
        self.settingsWriteFailure = nil

        presetApplyController.onStatusChange = { [weak self] status in
            self?.presetApplyStatus = status
        }
    }

    // Keep a preset's Keychain operation and SwiftData commit ordered across UI callbacks.
    func enqueueChatServerEdit(_ edit: @escaping @MainActor () async -> Void) {
        let previous = pendingChatServerEdit
        chatServerEditCount += 1
        pendingChatServerEdit = Task { [context] in
            await previous?.value
            if self.context === context { await edit() }
            chatServerEditCount -= 1
            if chatServerEditCount == 0 { pendingChatServerEdit = nil }
        }
    }

    func reportSettingsWriteFailure(_ error: Error) {
        settingsWriteFailure = SettingsWriteFailure(message: error.localizedDescription)
    }

    func clearSettingsWriteFailure() {
        settingsWriteFailure = nil
    }
}
