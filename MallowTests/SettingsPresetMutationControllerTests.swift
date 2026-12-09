import SwiftData
import XCTest
@testable import Mallow

@MainActor
final class SettingsPresetMutationControllerTests: XCTestCase {
    func testChatServerCreatePersistsAPIKeyAndDeleteClearsSelectedKey() throws {
        let harness = try makeHarness()
        var storedKeys: [String: String] = [:]
        var savedKeys: [(String, String)] = []
        var deletedAccounts: [String] = []
        let apiKeyStore = ChatAPIKeyStore(
            service: "test.service",
            loadString: { _, account in storedKeys[account] },
            saveString: { value, _, account in
                storedKeys[account] = value
                savedKeys.append((value, account))
                return .success(())
            },
            deleteString: { _, account in
                storedKeys.removeValue(forKey: account)
                deletedAccounts.append(account)
                return .success(())
            }
        )
        let manager = SettingsManager(chatAPIKeyStore: apiKeyStore)
        XCTAssertTrue(manager.attach(context: harness.context))
        let initialPresetID = try XCTUnwrap(manager.selectedChatServerPresetID)

        manager.chatSettings = ChatSettings(
            apiURL: "http://localhost:1234",
            selectedModel: "model-a",
            apiKey: "secret"
        )
        let preset = try XCTUnwrap(manager.createChatServerPreset(name: "Local"))
        let expectedAccount = apiKeyStore.account(forChatServerPresetID: preset.id)
        XCTAssertEqual(savedKeys.last?.0, "secret")
        XCTAssertEqual(savedKeys.last?.1, expectedAccount)
        XCTAssertEqual(storedKeys[expectedAccount], "secret")

        manager.selectChatServerPreset(preset.id)
        XCTAssertEqual(manager.selectedChatServerPresetID, preset.id)
        XCTAssertEqual(harness.appSettings.selectedChatServerPresetID, preset.id)

        manager.deleteChatServerPreset(preset.id)
        XCTAssertFalse(manager.chatServerPresets.contains(where: { $0.id == preset.id }))
        XCTAssertEqual(manager.selectedChatServerPresetID, initialPresetID)
        XCTAssertEqual(harness.appSettings.selectedChatServerPresetID, initialPresetID)
        XCTAssertEqual(manager.chatSettings.apiKey, "")
        XCTAssertNil(storedKeys[expectedAccount])
        XCTAssertEqual(deletedAccounts, [expectedAccount])

        manager.deleteChatServerPreset(initialPresetID)
        XCTAssertTrue(manager.chatServerPresets.isEmpty)
        XCTAssertNil(manager.selectedChatServerPresetID)
        XCTAssertNil(harness.appSettings.selectedChatServerPresetID)
    }

    func testVoicePresetSelectAndUpdateUseStoreRules() throws {
        let harness = try makeHarness()
        let preset = SettingsPresetStore.insert(
            VoicePreset(name: "Narrator", promptLang: "en"),
            context: harness.context,
            save: harness.save
        )
        var selectedID: UUID?

        XCTAssertTrue(SettingsPresetStore.select(
            id: preset.id,
            selectedID: &selectedID,
            appSettings: harness.appSettings,
            selectionKeyPath: \.selectedPresetID,
            save: harness.save
        ))
        XCTAssertEqual(selectedID, preset.id)
        XCTAssertEqual(harness.appSettings.selectedPresetID, preset.id)

        XCTAssertTrue(VoicePresetStore.update(
            id: preset.id,
            name: "Updated",
            refAudioPath: "/tmp/ref.wav",
            promptText: "calm",
            promptLang: nil,
            gptWeightsPath: nil,
            sovitsWeightsPath: nil,
            in: [preset],
            save: harness.save
        ))
        XCTAssertEqual(preset.name, "Updated")
        XCTAssertEqual(preset.refAudioPath, "/tmp/ref.wav")
        XCTAssertEqual(preset.promptText, "calm")
        XCTAssertEqual(preset.promptLang, "en")
    }

    func testSystemPromptSelectAndModeSpecificUpdateStaySeparated() throws {
        let harness = try makeHarness()
        let normal = SystemPromptPresetStore.create(
            mode: SystemPromptPresetStore.normalMode,
            name: "Normal",
            context: harness.context,
            save: harness.save
        )
        var selectedNormalID: UUID?

        XCTAssertTrue(SettingsPresetStore.select(
            id: normal.id,
            selectedID: &selectedNormalID,
            appSettings: harness.appSettings,
            selectionKeyPath: \.selectedNormalSystemPromptPresetID,
            save: harness.save
        ))
        XCTAssertEqual(harness.appSettings.selectedNormalSystemPromptPresetID, normal.id)

        XCTAssertTrue(SystemPromptPresetStore.updateNormalPreset(
            id: normal.id,
            name: "Normal Updated",
            prompt: "normal prompt",
            in: [normal],
            save: harness.save
        ))
        XCTAssertEqual(normal.mode, SystemPromptPresetStore.normalMode)
        XCTAssertEqual(normal.normalPrompt, "normal prompt")
        XCTAssertEqual(normal.voicePrompt, "")
    }

    private func makeHarness() throws -> PresetMutationHarness {
        let container = try ModelContainer(
            for: AppSettings.self,
            VoiceServerPreset.self,
            ChatServerPreset.self,
            VoicePreset.self,
            SystemPromptPreset.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let appSettings = AppSettings()
        context.insert(appSettings)
        try context.save()
        return PresetMutationHarness(context: context, appSettings: appSettings)
    }
}

@MainActor
private struct PresetMutationHarness {
    let context: ModelContext
    let appSettings: AppSettings

    func save(_ label: String) {
        try? context.save()
    }
}
