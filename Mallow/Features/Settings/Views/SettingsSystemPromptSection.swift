//
//  SettingsSystemPromptSection.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import SwiftUI

struct SettingsSystemPromptSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    let onDeleteNormalPromptPreset: () -> Void
    let onDeleteVoicePromptPreset: () -> Void

    var body: some View {
        SettingsPromptPresetSection(
            title: "SETTINGS_CHAT_PROMPT",
            promptPlaceholder: "SETTINGS_USED_FOR_CHAT",
            presets: viewModel.normalSystemPromptPresetList,
            selectedPresetID: $viewModel.selectedNormalSystemPromptPresetID,
            presetName: $viewModel.normalSystemPromptPresetName,
            prompt: $viewModel.normalSystemPromptPrompt,
            onCommit: viewModel.commitNormalSystemPromptEdits,
            onAdd: viewModel.addNormalSystemPromptPreset,
            onDelete: onDeleteNormalPromptPreset
        )

        SettingsPromptPresetSection(
            title: "SETTINGS_VOICE_PROMPT",
            promptPlaceholder: "SETTINGS_USED_FOR_VOICE",
            presets: viewModel.voiceSystemPromptPresetList,
            selectedPresetID: $viewModel.selectedVoiceSystemPromptPresetID,
            presetName: $viewModel.voiceSystemPromptPresetName,
            prompt: $viewModel.voiceSystemPromptPrompt,
            onCommit: viewModel.commitVoiceSystemPromptEdits,
            onAdd: viewModel.addVoiceSystemPromptPreset,
            onDelete: onDeleteVoicePromptPreset
        )
    }
}

private struct SettingsPromptPresetSection: View {
    let title: LocalizedStringKey
    let promptPlaceholder: LocalizedStringKey
    let presets: [SettingsPresetSummary]
    @Binding var selectedPresetID: UUID?
    @Binding var presetName: String
    @Binding var prompt: String
    let onCommit: () -> Void
    let onAdd: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Section {
            SettingsPresetControls(
                presets: presets,
                selectedID: $selectedPresetID,
                addHelp: "PROMPT_PRESET_ACTION_ADD",
                deleteHelp: "PROMPT_PRESET_ACTION_DELETE_SELECTED",
                onAdd: onAdd,
                onDelete: onDelete
            )

            LabeledTextField(
                label: "PRESET_NAME",
                placeholder: "PRESET_NAME_PLACEHOLDER",
                text: $presetName,
                onCommit: onCommit
            )
            LabeledTextEditor(
                label: "PROMPT_TITLE",
                placeholder: promptPlaceholder,
                text: $prompt,
                onCommit: onCommit
            )
        } header: {
            SettingsSectionHeader(title)
        }
    }
}
