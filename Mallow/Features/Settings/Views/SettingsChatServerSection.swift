//
//  SettingsChatServerSection.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import SwiftUI

struct SettingsChatServerSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    let detectedChatAPIFormatName: String
    let requestDeletion: (SettingsDeletionTarget) -> Void

    var body: some View {
        Section {
            SettingsPresetControls(
                presets: viewModel.chatServerPresetList,
                selectedID: $viewModel.selectedChatServerPresetID,
                onAdd: viewModel.addChatServerPreset,
                onDelete: { requestDeletion(.chatServerPreset) }
            )

            LabeledTextField(
                label: "PRESET_NAME",
                placeholder: "PRESET_NAME_PLACEHOLDER",
                text: $viewModel.chatServerPresetName,
                onCommit: { viewModel.commitChatServerEdits() }
            )

            LabeledTextField(
                label: "SETTINGS_SERVER_URL",
                placeholder: "SETTINGS_CHAT_SERVER_URL_PLACEHOLDER",
                text: $viewModel.apiURL,
                onCommit: { viewModel.commitChatServerEdits() }
            )

            LabeledContent {
                Picker("", selection: $viewModel.selectedChatAPIFormatPreference) {
                    ForEach(ChatProviderDescriptorRegistry.apiFormatOptions) { option in
                        Text(option.displayName).tag(option.preference)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            } label: {
                Text(LocalizedStringResource("SETTINGS_API_FORMAT", defaultValue: "API Format"))
            }

            if viewModel.selectedChatAPIFormatPreference == .automatic {
                Text(
                    String(
                        format: NSLocalizedString(
                            "SETTINGS_DETECTED_API_FORMAT", value: "Detected API Format: %@",
                            comment: "Shows the auto-detected API format under the API format picker"
                        ),
                        detectedChatAPIFormatName
                    )
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            LabeledSecureField(
                label: "SETTINGS_API_KEY",
                placeholder: "SETTINGS_API_KEY_PLACEHOLDER",
                text: $viewModel.chatAPIKey,
                onCommit: { viewModel.commitChatServerEdits() }
            )
        } header: {
            SettingsSectionHeader("SETTINGS_CHAT_SERVER")
        }
        .disabled(viewModel.isChangingChatServerPreset)
    }
}
