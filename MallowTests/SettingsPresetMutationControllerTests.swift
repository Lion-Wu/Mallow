import SwiftData
import Synchronization
import XCTest
@testable import Mallow

@MainActor
final class SettingsPresetMutationControllerTests: XCTestCase {
    func testAttachReadsSelectedKeyOnceOffMainThreadForEachStore() async throws {
        let reads = Mutex<[String]>([])
        let manager = SettingsManager(chatAPIKeyStore: ChatAPIKeyStore(loadString: { _, account in
            XCTAssertFalse(Thread.isMainThread)
            reads.withLock { $0.append(account) }
            return "test-key"
        }))
        var expected: [String] = []
        for _ in 0..<2 {
            let harness = try makeHarness()
            let selected = ChatServerPreset(name: "Selected")
            harness.context.insert(selected)
            harness.context.insert(ChatServerPreset(name: "Other"))
            harness.appSettings.selectedChatServerPresetID = selected.id
            try harness.context.save()

            let attached = await manager.attach(context: harness.context)
            XCTAssertTrue(attached)
            XCTAssertEqual(manager.chatSettings.apiKey, "test-key")
            expected.append(ChatAPIKeyStore.account(forChatServerPresetID: selected.id))
            XCTAssertEqual(reads.withLock { $0 }, expected)
        }
    }

    func testChatServerCreatePersistsAPIKeyAndDeleteClearsSelectedKey() async throws {
        let harness = try makeHarness()
        let storedKeys = Mutex<[String: String]>([:])
        let deletedAccounts = Mutex<[String]>([])
        let apiKeyStore = ChatAPIKeyStore(
            service: "test.service",
            loadString: { _, account in
                XCTAssertFalse(Thread.isMainThread)
                return storedKeys.withLock { $0[account] }
            },
            saveString: { value, _, account in
                storedKeys.withLock { $0[account] = value }
                return .success(())
            },
            deleteString: { _, account in
                storedKeys.withLock { $0[account] = nil }
                deletedAccounts.withLock { $0.append(account) }
                return .success(())
            }
        )
        let manager = SettingsManager(chatAPIKeyStore: apiKeyStore)
        let attached = await manager.attach(context: harness.context)
        XCTAssertTrue(attached)
        let initialPresetID = try XCTUnwrap(manager.selectedChatServerPresetID)

        manager.chatSettings = ChatSettings(
            apiURL: "http://localhost:1234",
            selectedModel: "model-a",
            apiKey: "secret"
        )
        let created = await manager.createChatServerPreset(name: "Local")
        let preset = try XCTUnwrap(created)
        let expectedAccount = ChatAPIKeyStore.account(forChatServerPresetID: preset.id)
        XCTAssertEqual(storedKeys.withLock { $0 }, [expectedAccount: "secret"])

        await manager.selectChatServerPreset(preset.id)
        XCTAssertEqual(manager.selectedChatServerPresetID, preset.id)
        XCTAssertEqual(harness.appSettings.selectedChatServerPresetID, preset.id)

        await manager.deleteChatServerPreset(preset.id)
        XCTAssertFalse(manager.chatServerPresets.contains(where: { $0.id == preset.id }))
        XCTAssertEqual(manager.selectedChatServerPresetID, initialPresetID)
        XCTAssertEqual(harness.appSettings.selectedChatServerPresetID, initialPresetID)
        XCTAssertEqual(manager.chatSettings.apiKey, "")
        XCTAssertNil(storedKeys.withLock { $0[expectedAccount] })
        XCTAssertEqual(deletedAccounts.withLock { $0 }, [expectedAccount])

        await manager.deleteChatServerPreset(initialPresetID)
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
