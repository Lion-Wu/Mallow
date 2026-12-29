//
//  SettingsPersistenceController.swift
//  Mallow
//
//  Created by OpenAI Codex on 2026/06/13.
//

import Foundation
import SwiftData

struct SettingsPersistenceLoad {
    let entity: AppSettings
    let loadedState: AppSettingsLoadedState
}

@MainActor
final class SettingsPersistenceController {
    private(set) var context: ModelContext?
    private(set) var entity: AppSettings?

    func attach(
        context: ModelContext,
        chatAPIKeyForPreset: @MainActor (UUID?) async -> String,
        defaultHapticFeedbackEnabled: Bool,
        defaultAPIAdvancedSettings: APIAdvancedSettings,
        deferSave: Bool = false
    ) async throws -> SettingsPersistenceLoad? {
        guard self.context !== context else { return nil }
        self.context = context
        self.entity = nil

        let loadedEntity = try AppSettingsStore.loadOrCreate(
            in: context,
            defaultHapticFeedbackEnabled: defaultHapticFeedbackEnabled,
            defaultAPIAdvancedSettings: defaultAPIAdvancedSettings
        )
        entity = loadedEntity

        let apiKey = await chatAPIKeyForPreset(loadedEntity.selectedChatServerPresetID)
        guard self.context === context else { return nil }
        let loadedState = AppSettingsStore.loadedState(
            from: loadedEntity,
            chatAPIKey: apiKey,
            defaultAPIAdvancedSettings: defaultAPIAdvancedSettings
        )
        if !deferSave {
            saveContext(label: "initialize app settings")
        }

        return SettingsPersistenceLoad(entity: loadedEntity, loadedState: loadedState)
    }

    func saveContext(label: String) {
        do {
            try saveContextOrThrow(label: label)
        } catch {
            print("SwiftData save failed (\(label)): \(error)")
        }
    }

    func saveContextOrThrow(label: String) throws {
        guard let context else { return }
        guard context.hasChanges else { return }
        try context.save()
    }

    func discardBinding() {
        context?.rollback()
        entity = nil
        context = nil
    }

    func rollbackPendingChanges() {
        context?.rollback()
    }
}
