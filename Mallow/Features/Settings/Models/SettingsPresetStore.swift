//
//  SettingsPresetStore.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation
import SwiftData

protocol SettingsPresetModel: PersistentModel {
    var id: UUID { get }
    var name: String { get set }
    var updatedAt: Date { get set }
}

extension ChatServerPreset: SettingsPresetModel {}
extension VoiceServerPreset: SettingsPresetModel {}
extension VoicePreset: SettingsPresetModel {}
extension SystemPromptPreset: SettingsPresetModel {}

struct SettingsPresetSummary: Identifiable, Equatable {
    var id: UUID
    var name: String
}

@MainActor
enum SettingsPresetStore {
    static func fetch<Preset: SettingsPresetModel>(
        _ type: Preset.Type = Preset.self,
        from context: ModelContext
    ) throws -> [Preset] {
        try context.fetch(FetchDescriptor<Preset>())
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    static func selected<Preset: SettingsPresetModel>(in presets: [Preset], id: UUID?) -> Preset? {
        presets.first { $0.id == id }
    }

    static func summaries<Preset: SettingsPresetModel>(from presets: [Preset]) -> [SettingsPresetSummary] {
        presets.map { SettingsPresetSummary(id: $0.id, name: $0.name) }
    }

    static func ensureDefaultIfNeeded<Preset: SettingsPresetModel>(
        presets: inout [Preset],
        appSettings: AppSettings,
        selectionKeyPath: ReferenceWritableKeyPath<AppSettings, UUID?>,
        context: ModelContext,
        save: (String) -> Void,
        makeDefault: () -> Preset
    ) -> UUID? {
        if presets.isEmpty {
            let fallback = makeDefault()
            context.insert(fallback)
            save("insert default preset")
            presets = [fallback]

            appSettings[keyPath: selectionKeyPath] = fallback.id
            save("select default preset")
            return fallback.id
        }

        if appSettings[keyPath: selectionKeyPath] == nil {
            appSettings[keyPath: selectionKeyPath] = presets.first?.id
            save("seed selected preset")
        }
        return appSettings[keyPath: selectionKeyPath]
    }

    static func validSelectionID<Preset: SettingsPresetModel>(
        in presets: [Preset],
        appSettings: AppSettings,
        selectionKeyPath: ReferenceWritableKeyPath<AppSettings, UUID?>,
        save: (String) -> Void
    ) -> UUID? {
        guard !presets.isEmpty else { return nil }
        if let selected = appSettings[keyPath: selectionKeyPath],
           presets.contains(where: { $0.id == selected }) {
            return selected
        }

        let fallback = presets.first?.id
        appSettings[keyPath: selectionKeyPath] = fallback
        save("repair selected preset")
        return fallback
    }

    @discardableResult
    static func select(
        id: UUID?,
        selectedID: inout UUID?,
        appSettings: AppSettings,
        selectionKeyPath: ReferenceWritableKeyPath<AppSettings, UUID?>,
        save: (String) -> Void
    ) -> Bool {
        guard selectedID != id else { return false }
        selectedID = id
        appSettings[keyPath: selectionKeyPath] = id
        save("select preset")
        return true
    }

    static func insert<Preset: SettingsPresetModel>(
        _ preset: Preset,
        context: ModelContext,
        save: (String) -> Void
    ) -> Preset {
        context.insert(preset)
        save("create preset")
        return preset
    }

    @discardableResult
    static func delete<Preset: SettingsPresetModel>(
        id: UUID,
        from presets: [Preset],
        selectedID: inout UUID?,
        appSettings: AppSettings?,
        selectionKeyPath: ReferenceWritableKeyPath<AppSettings, UUID?>,
        context: ModelContext,
        save: (String) -> Void
    ) -> Bool {
        guard let target = presets.first(where: { $0.id == id }) else { return false }
        if selectedID == id {
            let fallback = presets.first(where: { $0.id != id })?.id
            selectedID = fallback
            appSettings?[keyPath: selectionKeyPath] = fallback
        }
        context.delete(target)
        save("delete preset")
        return true
    }

    @discardableResult
    static func delete<Preset: SettingsPresetModel>(
        id: UUID,
        from presets: [Preset],
        context: ModelContext,
        save: (String) -> Void
    ) -> Bool {
        guard let target = presets.first(where: { $0.id == id }) else { return false }
        context.delete(target)
        save("delete preset")
        return true
    }
}

@MainActor
enum ChatServerPresetStore {
    static func apiFormatPreference(
        for presetID: UUID?,
        in presets: [ChatServerPreset]
    ) -> ChatAPIFormatPreference {
        guard let preset = SettingsPresetStore.selected(in: presets, id: presetID) else {
            return .automatic
        }
        let raw = preset.apiFormatPreferenceRaw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ChatAPIFormatPreference(rawValue: raw) ?? .automatic
    }

    static func create(
        name: String,
        apiURL: String,
        selectedModel: String,
        apiFormatPreference: ChatAPIFormatPreference,
        context: ModelContext,
        save: (String) -> Void
    ) -> ChatServerPreset {
        SettingsPresetStore.insert(
            ChatServerPreset(
                name: name,
                apiURL: apiURL,
                selectedModel: selectedModel,
                apiFormatPreferenceRaw: apiFormatPreference == .automatic ? nil : apiFormatPreference.rawValue
            ),
            context: context,
            save: save
        )
    }
}

@MainActor
enum VoicePresetStore {
    static func update(
        id: UUID,
        name: String?,
        refAudioPath: String?,
        promptText: String?,
        promptLang: String?,
        gptWeightsPath: String?,
        sovitsWeightsPath: String?,
        in presets: [VoicePreset],
        save: (String) -> Void
    ) -> Bool {
        guard let preset = presets.first(where: { $0.id == id }) else { return false }
        let changed = (name.map { $0 != preset.name } ?? false)
            || (refAudioPath.map { $0 != preset.refAudioPath } ?? false)
            || (promptText.map { $0 != preset.promptText } ?? false)
            || (promptLang.map { $0 != preset.promptLang } ?? false)
            || (gptWeightsPath.map { $0 != preset.gptWeightsPath } ?? false)
            || (sovitsWeightsPath.map { $0 != preset.sovitsWeightsPath } ?? false)
        guard changed else { return false }

        if let name { preset.name = name }
        if let refAudioPath { preset.refAudioPath = refAudioPath }
        if let promptText { preset.promptText = promptText }
        if let promptLang { preset.promptLang = promptLang }
        if let gptWeightsPath { preset.gptWeightsPath = gptWeightsPath }
        if let sovitsWeightsPath { preset.sovitsWeightsPath = sovitsWeightsPath }
        preset.updatedAt = Date()
        save("update voice preset")
        return true
    }
}
