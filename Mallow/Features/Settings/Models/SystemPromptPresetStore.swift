//
//  SystemPromptPresetStore.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation
import SwiftData

struct SystemPromptPresetSelectionRepair: Equatable {
    let normalID: UUID
    let voiceID: UUID
    let didRepairPersistedSelection: Bool
}

enum SystemPromptPresetStore {
    static let normalMode = "normal"
    static let voiceMode = "voice"

    static func normalPresets(from presets: [SystemPromptPreset]) -> [SystemPromptPreset] {
        presets.filter { $0.mode == normalMode }
    }

    static func voicePresets(from presets: [SystemPromptPreset]) -> [SystemPromptPreset] {
        presets.filter { $0.mode == voiceMode }
    }

    @MainActor
    static func ensureDefaultsIfNeeded(
        presets: inout [SystemPromptPreset],
        context: ModelContext,
        save: (String) -> Void
    ) {
        var missingDefaults: [SystemPromptPreset] = []
        if normalPresets(from: presets).isEmpty {
            missingDefaults.append(defaultPreset(mode: normalMode))
        }
        if voicePresets(from: presets).isEmpty {
            missingDefaults.append(defaultPreset(mode: voiceMode))
        }
        guard !missingDefaults.isEmpty else { return }

        missingDefaults.forEach { context.insert($0) }
        save("ensure default system prompt presets")
        presets.append(contentsOf: missingDefaults)
        presets.sort { $0.updatedAt > $1.updatedAt }
    }

    static func repairedSelection(
        in presets: [SystemPromptPreset],
        selectedNormalID: UUID?,
        persistedNormalID: UUID?,
        selectedVoiceID: UUID?,
        persistedVoiceID: UUID?
    ) -> SystemPromptPresetSelectionRepair? {
        guard let normalFallback = normalPresets(from: presets).first?.id,
              let voiceFallback = voicePresets(from: presets).first?.id else { return nil }

        let byID = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, $0) })
        var didRepair = false

        func resolve(selected: UUID?, persisted: UUID?, mode: String, fallback: UUID) -> UUID {
            if let candidate = selected ?? persisted, byID[candidate]?.mode == mode {
                return candidate
            }
            didRepair = true
            return fallback
        }

        let normalID = resolve(selected: selectedNormalID, persisted: persistedNormalID, mode: normalMode, fallback: normalFallback)
        let voiceID = resolve(selected: selectedVoiceID, persisted: persistedVoiceID, mode: voiceMode, fallback: voiceFallback)
        return SystemPromptPresetSelectionRepair(
            normalID: normalID,
            voiceID: voiceID,
            didRepairPersistedSelection: didRepair
        )
    }

    @MainActor
    static func create(
        mode: String,
        name: String,
        context: ModelContext,
        save: (String) -> Void
    ) -> SystemPromptPreset {
        SettingsPresetStore.insert(
            SystemPromptPreset(name: name, mode: mode),
            context: context,
            save: save
        )
    }

    static func updateNormalPreset(
        id: UUID,
        name: String?,
        prompt: String?,
        in presets: [SystemPromptPreset],
        save: (String) -> Void
    ) -> Bool {
        updateModePreset(
            id: id,
            mode: normalMode,
            name: name,
            prompt: prompt,
            promptKeyPath: \.normalPrompt,
            otherPromptKeyPath: \.voicePrompt,
            in: presets,
            save: save
        )
    }

    static func updateVoicePreset(
        id: UUID,
        name: String?,
        prompt: String?,
        in presets: [SystemPromptPreset],
        save: (String) -> Void
    ) -> Bool {
        updateModePreset(
            id: id,
            mode: voiceMode,
            name: name,
            prompt: prompt,
            promptKeyPath: \.voicePrompt,
            otherPromptKeyPath: \.normalPrompt,
            in: presets,
            save: save
        )
    }

    private static func updateModePreset(
        id: UUID,
        mode: String,
        name: String?,
        prompt: String?,
        promptKeyPath: ReferenceWritableKeyPath<SystemPromptPreset, String>,
        otherPromptKeyPath: ReferenceWritableKeyPath<SystemPromptPreset, String>,
        in presets: [SystemPromptPreset],
        save: (String) -> Void
    ) -> Bool {
        guard let preset = presets.first(where: { $0.id == id }) else { return false }
        let changed = preset.mode != mode
            || (name.map { $0 != preset.name } ?? false)
            || (prompt.map { $0 != preset[keyPath: promptKeyPath] } ?? false)
            || !preset[keyPath: otherPromptKeyPath].isEmpty
        guard changed else { return false }

        preset.mode = mode
        if let name { preset.name = name }
        if let prompt { preset[keyPath: promptKeyPath] = prompt }
        preset[keyPath: otherPromptKeyPath] = ""
        preset.updatedAt = Date()
        save("update \(mode) system prompt preset")
        return true
    }

    private static func defaultPreset(mode: String) -> SystemPromptPreset {
        SystemPromptPreset(
            name: String(localized: "COMMON_DEFAULT", defaultValue: "Default"),
            mode: mode
        )
    }
}
