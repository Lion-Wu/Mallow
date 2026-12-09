//
//  SettingsAdvancedAPIMetadataSection.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import SwiftUI

struct SettingsAdvancedAPIMetadataSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var settingsManager: SettingsManager

    private var context: SettingsAdvancedAPIContext {
        SettingsAdvancedAPIContext(viewModel: viewModel, settingsManager: settingsManager)
    }

    var body: some View {
        Section {
            SettingsAdvancedAPIMetadataRow("MODEL_PROVIDER", context.currentProvider.displayName)
            SettingsAdvancedAPIMetadataRow("MESSAGE_REQUEST_STYLE", context.currentRequestStyleDisplayName)
            SettingsAdvancedAPIMetadataRow(LocalizedStringResource("SETTINGS_API_FORMAT", defaultValue: "API Format"), context.selectedAPIFormatDisplayName)
            SettingsAdvancedAPIMetadataRow("MODEL_FETCHED_LIST", "\(viewModel.availableModels.count)")
            if let endpoint = viewModel.lastModelFetchEndpoint {
                SettingsAdvancedAPIMetadataRow("SETTINGS_MODELS_ENDPOINT", endpoint.modelsURL.absoluteString)
                SettingsAdvancedAPIMetadataRow("SETTINGS_CHAT_ENDPOINT", endpoint.chatURL.absoluteString)
            } else {
                SettingsAdvancedAPIMetadataRow("SETTINGS_MODELS_ENDPOINT", String(localized: "MODEL_NOT_FETCHED", defaultValue: "Not fetched"))
            }

            if let metadata = context.selectedModelMetadata {
                SettingsModelMetadataDisclosure(
                    title: Text("MODEL_SELECTED_METADATA"),
                    model: metadata,
                    context: context,
                    isDetailed: true
                )
            }

            if !viewModel.lastFetchedModelMetadata.isEmpty {
                DisclosureGroup("MODEL_FETCHED_METADATA") {
                    ForEach(Array(viewModel.lastFetchedModelMetadata.enumerated()), id: \.offset) { _, model in
                        SettingsModelMetadataDisclosure(
                            title: Text(verbatim: model.id),
                            model: model,
                            context: context,
                            isDetailed: false
                        )
                    }
                }
            }
        } header: {
            SettingsSectionHeader("MODEL_LIST_METADATA")
        }
    }
}

private struct SettingsModelMetadataDisclosure: View {
    let title: Text
    let model: ModelInfo
    let context: SettingsAdvancedAPIContext
    let isDetailed: Bool

    var body: some View {
        DisclosureGroup {
            if isDetailed {
                SettingsAdvancedAPIMetadataRow("COMMON_ID", model.id)
            }
            SettingsAdvancedAPIMetadataRow("DATA_OBJECT", model.object ?? context.localizedUnknown)
            SettingsAdvancedAPIMetadataRow("DATA_OWNER", model.owned_by ?? context.localizedUnknown)
            SettingsAdvancedAPIMetadataRow("COMMON_TYPE", model.type ?? model.arch ?? context.localizedUnknown)
            SettingsAdvancedAPIMetadataRow(
                "MODEL_INPUT_MODALITIES",
                context.joined(
                    model.architecture?.input_modalities ??
                        model.input_modalities ??
                        model.capabilities?.input_modalities
                )
            )
            if isDetailed {
                SettingsAdvancedAPIMetadataRow("MODEL_MODALITIES", context.joined(model.modalities ?? model.capabilities?.modalities))
            }
            SettingsAdvancedAPIMetadataRow("MODEL_SUPPORTED_PARAMETERS", context.joined(model.supported_parameters ?? model.capabilities?.supported_parameters))
            SettingsAdvancedAPIMetadataRow("MODEL_IMAGE_INPUT", context.optionalBool(model.supportsImageInputHint))
            if isDetailed {
                if let thinking = model.thinkingCapabilityHint(
                    provider: context.currentProvider,
                    requestStyle: context.currentRequestStyle
                ) {
                    SettingsAdvancedAPIMetadataRow(
                        "THINKING_OPTIONS",
                        thinking.hasKnownOptions
                            ? context.joined(thinking.options.filter { $0 != .serverDefault }.map(\.rawValue))
                            : String(localized: "COMMON_NOT_DETECTED", defaultValue: "Not detected")
                    )
                    SettingsAdvancedAPIMetadataRow("THINKING_PARAMETER", thinking.requestParameter?.rawValue ?? String(localized: "SETTINGS_PROVIDER_DEFAULT", defaultValue: "Provider default"))
                } else {
                    SettingsAdvancedAPIMetadataRow("THINKING_OPTIONS", String(localized: "COMMON_NOT_DETECTED", defaultValue: "Not detected"))
                }
            }
            SettingsRawJSONPreviewBlock(
                title: isDetailed ? "MODEL_RAW_JSON" : "METADATA_RAW_JSON",
                value: model.rawMetadata
            )
        } label: {
            title
        }
    }
}

private struct SettingsRawJSONPreviewBlock: View {
    let title: LocalizedStringKey
    let value: JSONValue?
    @State private var previewText: String?

    private var missingText: String {
        String(localized: "METADATA_NOT_CAPTURED", defaultValue: "Raw metadata was not captured.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let previewText {
                ScrollView(.horizontal) {
                    Text(previewText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if value == nil {
                Text(missingText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("COMMON_LOADING")
                        .foregroundStyle(.secondary)
                }
                .task {
                    if previewText == nil {
                        previewText = value?.debugPreviewJSONString() ?? missingText
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}
