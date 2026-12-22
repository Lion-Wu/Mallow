//
//  SettingsView.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.22.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

enum SettingsDeletionTarget: String, Identifiable {
    case voicePreset
    case chatServerPreset
    case voiceServerPreset
    case normalPromptPreset
    case voicePromptPreset

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .voicePreset, .chatServerPreset, .voiceServerPreset:
            return "PRESET_DELETE_CONFIRMATION"
        case .normalPromptPreset, .voicePromptPreset:
            return "PROMPT_PRESET_DELETE_CONFIRMATION"
        }
    }
}

private enum SettingsNavigationDestination: Hashable {
    case advancedAPISettings
    case dataManagement
}

#if os(macOS)
private enum MacSettingsTab: Hashable {
    case servers
    case chat
    case voiceOutput
    case developer
}
#endif

// MARK: - Settings View

struct SettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel: SettingsViewModel
    @ObservedObject private var settingsManager: SettingsManager
    @State private var pendingDeletionTarget: SettingsDeletionTarget?
    @Environment(\.dismiss) private var dismiss
#if os(macOS)
    @State private var macSelectedSettingsTab: MacSettingsTab = .servers
    @State private var showingDataManagement = false
    @State private var macShowingDeveloperDefaultsConfirmation = false
#endif

    init(settingsManager: SettingsManager = .shared) {
        _settingsManager = ObservedObject(wrappedValue: settingsManager)
        _viewModel = StateObject(wrappedValue: SettingsViewModel(settingsManager: settingsManager))
    }

    private var detectedChatAPIFormatName: String {
        SettingsAdvancedAPIContext(viewModel: viewModel, settingsManager: settingsManager)
            .detectedAPIFormatName
    }

    var body: some View {
        #if os(macOS)
        applyCommonModifiers(
            macSettingsContent
                .overlay(WindowSizeReader().allowsHitTesting(false))
        )
        .sheet(isPresented: $showingDataManagement, onDismiss: {
            viewModel.refreshFromSettingsManager()
        }) {
            NavigationStack {
                DataManagementView(commitEdits: viewModel.commitPendingEdits)
            }
            .frame(minWidth: 720, idealWidth: 780, minHeight: 600, idealHeight: 680)
        }
        .onPreferenceChange(WindowSizePreferenceKey.self) { _ in
            SettingsWindowSizer.updateWindowSizeIfNeeded()
        }
        #else
        applyCommonModifiers(
            NavigationStack {
                Form {
                    chatSection
                    serverSection
                    SettingsChatModelSection(viewModel: viewModel)
                    SettingsToolUseSection(viewModel: viewModel)
                    systemPromptSection
                    presetSection
                    voiceOutputSection
                    developerSection
                    applicationInfoSection
                }
                .navigationBarTitle(Text(LocalizedStringResource("SETTINGS_TITLE", defaultValue: "Settings")), displayMode: .inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("COMMON_ACTION_CLOSE") { dismiss() }
                    }
                }
                .navigationDestination(for: SettingsNavigationDestination.self) { destination in
                    switch destination {
                    case .advancedAPISettings:
                        SettingsAdvancedAPIView(viewModel: viewModel, settingsManager: settingsManager)
                    case .dataManagement:
                        DataManagementView(commitEdits: viewModel.commitPendingEdits)
                    }
                }
            }
        )
        #endif
    }

    @ViewBuilder
    private func applyCommonModifiers<Content: View>(_ content: Content) -> some View {
        content
            .background(AppBackgroundView())
            .task {
                viewModel.refreshFromSettingsManager()
            }
            .onDisappear {
                viewModel.commitPendingEdits()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    viewModel.commitPendingEdits()
                }
            }
            .alert(
                pendingDeletionTarget?.title ?? LocalizedStringResource("COMMON_ACTION_DELETE", defaultValue: "Delete"),
                isPresented: deletionAlertBinding
            ) {
                Button(LocalizedStringResource("COMMON_ACTION_DELETE", defaultValue: "Delete"), role: .destructive, action: performPendingDeletion)
                Button("COMMON_ACTION_CANCEL", role: .cancel) {
                    pendingDeletionTarget = nil
                }
            } message: {
                Text(LocalizedStringResource("COMMON_IRREVERSIBLE_WARNING", defaultValue: "This action cannot be undone."))
            }
            .alert(LocalizedStringResource("COMMON_ERROR_TITLE", defaultValue: "Error"), isPresented: settingsWriteFailureAlertBinding) {
                Button("COMMON_ACTION_CLOSE") {
                    settingsManager.clearSettingsWriteFailure()
                }
            } message: {
                Text(settingsManager.settingsWriteFailure?.message ?? "")
            }
    }

    private var deletionAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingDeletionTarget != nil },
            set: { if !$0 { pendingDeletionTarget = nil } }
        )
    }

    private var settingsWriteFailureAlertBinding: Binding<Bool> {
        Binding(
            get: { settingsManager.settingsWriteFailure != nil },
            set: { if !$0 { settingsManager.clearSettingsWriteFailure() } }
        )
    }

    private func requestDeletion(_ target: SettingsDeletionTarget) {
        pendingDeletionTarget = target
    }

    private func performPendingDeletion() {
        guard let target = pendingDeletionTarget else { return }
        pendingDeletionTarget = nil

        switch target {
        case .voicePreset:
            viewModel.deleteCurrentPreset()
        case .chatServerPreset:
            viewModel.deleteSelectedChatServerPreset()
        case .voiceServerPreset:
            viewModel.deleteSelectedVoiceServerPreset()
        case .normalPromptPreset:
            viewModel.deleteSelectedNormalSystemPromptPreset()
        case .voicePromptPreset:
            viewModel.deleteSelectedVoiceSystemPromptPreset()
        }
    }

    // MARK: - Sections

    #if !os(macOS)
    private var applicationInfoSection: some View {
        Section {
            NavigationLink {
                AboutView()
            } label: {
                Text(LocalizedStringResource("ABOUT_TITLE", defaultValue: "About \(ApplicationInformation.name)"))
            }
        }
    }
    #endif

#if os(macOS)
    private var macSettingsContent: some View {
        TabView(selection: $macSelectedSettingsTab) {
            Form {
                chatSection
                serverSection
            }
            .formStyle(.grouped)
            .tabItem { Label("SETTINGS_SERVERS", systemImage: "server.rack") }
            .tag(MacSettingsTab.servers)

            Form {
                SettingsChatModelSection(viewModel: viewModel)
                SettingsToolUseSection(viewModel: viewModel)
                systemPromptSection
            }
            .formStyle(.grouped)
            .tabItem { Label("CHAT_TITLE", systemImage: "text.bubble.fill") }
            .tag(MacSettingsTab.chat)

            Form {
                presetSection
                voiceOutputSection
            }
            .formStyle(.grouped)
            .tabItem { Label("SETTINGS_VOICE_SETTINGS", systemImage: "speaker.wave.3.fill") }
            .tag(MacSettingsTab.voiceOutput)

            Form {
                developerSection
            }
            .formStyle(.grouped)
            .tabItem { Label("SETTINGS_ADVANCED", systemImage: "wrench.and.screwdriver") }
            .tag(MacSettingsTab.developer)
        }
        .scenePadding()
        .frame(
            width: MacSettingsLayout.topLevelContentSize.width,
            height: MacSettingsLayout.topLevelContentSize.height,
            alignment: .top
        )
    }
#endif

    private var chatSection: some View {
        SettingsChatServerSection(
            viewModel: viewModel,
            detectedChatAPIFormatName: detectedChatAPIFormatName,
            requestDeletion: requestDeletion(_:)
        )
    }

    private var serverSection: some View {
        Section {
            #if os(macOS)
            LabeledContent("VOICE_SPEECH_PROVIDER") {
                Picker("", selection: $viewModel.ttsProvider) {
                    ForEach(TTSProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .labelsHidden()
            }
            #else
            Picker("VOICE_SPEECH_PROVIDER", selection: $viewModel.ttsProvider) {
                ForEach(TTSProvider.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }
            .pickerStyle(.menu)
            #endif

            if viewModel.ttsProvider == .gptSoVITS {
                SettingsPresetControls(
                    presets: viewModel.voiceServerPresetList,
                    selectedID: $viewModel.selectedVoiceServerPresetID,
                    onAdd: viewModel.addVoiceServerPreset,
                    onDelete: { requestDeletion(.voiceServerPreset) }
                )

                LabeledTextField(
                    label: "PRESET_NAME",
                    placeholder: "PRESET_NAME_PLACEHOLDER",
                    text: $viewModel.voiceServerPresetName,
                    onCommit: { viewModel.commitVoiceServerEdits() }
                )

                LabeledTextField(
                    label: "SETTINGS_SERVER_URL",
                    placeholder: "SETTINGS_VOICE_SERVER_URL_PLACEHOLDER",
                    text: $viewModel.serverAddress,
                    onCommit: { viewModel.commitVoiceServerEdits() }
                )
            }
        } header: {
            SettingsSectionHeader("SETTINGS_VOICE_SERVER")
        }
    }

    private var presetSection: some View {
        SettingsVoicePresetSection(
            viewModel: viewModel,
            settingsManager: settingsManager,
            requestDeletion: requestDeletion(_:)
        )
    }

    private var voiceOutputSection: some View {
        Section {
            if viewModel.ttsProvider == .gptSoVITS {
                LabeledTextField(
                    label: "VOICE_TEXT_LANGUAGE",
                    placeholder: "VOICE_LANGUAGE_PLACEHOLDER",
                    text: $viewModel.textLang,
                    onCommit: { viewModel.commitVoiceServerEdits() }
                )
            }

            Toggle("SETTINGS_STREAMING", isOn: $viewModel.enableStreaming)
            if viewModel.ttsProvider == .gptSoVITS {
                #if os(macOS)
                LabeledContent("VOICE_SPLIT_METHOD") {
                    splitMethodPicker
                        .labelsHidden()
                }
                #else
                splitMethodPicker
                #endif
            }
        } header: {
            SettingsSectionHeader("SETTINGS_VOICE_SETTINGS")
        }
    }

    private var splitMethodPicker: some View {
        Picker("VOICE_SPLIT_METHOD", selection: $viewModel.autoSplit) {
            Text("VOICE_SPLIT_NONE").tag("cut0")
            Text("VOICE_SPLIT_FOUR_SENTENCES").tag("cut1")
            Text("VOICE_SPLIT_FIFTY_CHARACTERS").tag("cut2")
            Text("VOICE_SPLIT_CHINESE_PERIOD").tag("cut3")
            Text("VOICE_SPLIT_ENGLISH_PERIOD").tag("cut4")
            Text("VOICE_SPLIT_PUNCTUATION").tag("cut5")
        }
        .disabled(viewModel.enableStreaming)
    }

    @ViewBuilder
    private var developerSection: some View {
        Section {
            #if !os(macOS)
            Toggle("SETTINGS_HAPTIC_FEEDBACK", isOn: $viewModel.hapticFeedbackEnabled)
            #endif
            #if os(macOS)
            Button { showingDataManagement = true } label: {
                HStack {
                    Label("DATA_MANAGEMENT", systemImage: "externaldrive")
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #else
            NavigationLink(value: SettingsNavigationDestination.dataManagement) {
                Label("DATA_MANAGEMENT", systemImage: "externaldrive")
            }
            #endif
        } header: {
            SettingsSectionHeader("SETTINGS_ADVANCED")
        }

        Section {
            Toggle(
                "SETTINGS_DEVELOPER_MODE",
                isOn: Binding(
                    get: { settingsManager.developerModeEnabled },
                    set: { settingsManager.updateDeveloperModeEnabled($0) }
                )
            )
        }

        #if os(macOS)
        if settingsManager.developerModeEnabled {
            SettingsDeveloperRequestPolicySection(viewModel: viewModel)
            SettingsDeveloperToolUseSection(viewModel: viewModel)
            SettingsAdvancedAPISectionsContent(viewModel: viewModel, settingsManager: settingsManager)
            SettingsDeveloperDefaultsSection(
                viewModel: viewModel,
                showingResetConfirmation: $macShowingDeveloperDefaultsConfirmation
            )
        }
        #else
        if settingsManager.developerModeEnabled {
            Section {
                NavigationLink(value: SettingsNavigationDestination.advancedAPISettings) {
                    Label("SETTINGS_ADVANCED_OPTIONS", systemImage: "slider.horizontal.3")
                }
            }
        }
        #endif
    }

    private var systemPromptSection: some View {
        SettingsSystemPromptSection(
            viewModel: viewModel,
            onDeleteNormalPromptPreset: { requestDeletion(.normalPromptPreset) },
            onDeleteVoicePromptPreset: { requestDeletion(.voicePromptPreset) }
        )
    }
}

#Preview {
    SettingsView(settingsManager: .shared)
}
