import SwiftData
import XCTest
@testable import Mallow

final class SettingsPersistenceControllerTests: XCTestCase {
    @MainActor
    func testAttachLoadsAndKeepsSingleBinding() async throws {
        let presetID = UUID()
        let container = try ModelContainer(
            for: AppSettings.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let settings = AppSettings(
            apiURL: "https://chat.example.com",
            selectedModel: "model-a",
            selectedChatServerPresetID: presetID,
            developerModeEnabled: true,
            hapticFeedbackEnabled: true
        )
        context.insert(settings)
        try context.save()

        let controller = SettingsPersistenceController()
        let load = try await controller.attach(
            context: context,
            chatAPIKeyForPreset: { id in id == presetID ? "secret-key" : "" },
            defaultHapticFeedbackEnabled: true,
            defaultAPIAdvancedSettings: .defaults
        )

        XCTAssertNotNil(load)
        XCTAssertTrue(controller.entity === settings)
        XCTAssertEqual(load?.loadedState.chatSettings.apiKey, "secret-key")
        XCTAssertTrue(load?.loadedState.hapticFeedbackEnabled == true)
        XCTAssertEqual(settings.hapticFeedbackEnabled, true)
        XCTAssertNotNil(settings.apiAdvancedSettingsJSON)

        let secondAttach = try await controller.attach(
            context: context,
            chatAPIKeyForPreset: { _ in "other-key" },
            defaultHapticFeedbackEnabled: false,
            defaultAPIAdvancedSettings: .defaults
        )
        XCTAssertNil(secondAttach)
        XCTAssertEqual(controller.entity?.selectedChatServerPresetID, presetID)
    }

    @MainActor
    func testAttachReloadsStateWhenResetProvidesNewContext() async throws {
        let firstContainer = try ModelContainer(
            for: AppSettings.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let firstContext = ModelContext(firstContainer)
        firstContext.insert(AppSettings(apiURL: "https://old.example.com"))
        try firstContext.save()

        let secondContainer = try ModelContainer(
            for: AppSettings.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let secondContext = ModelContext(secondContainer)
        secondContext.insert(AppSettings(apiURL: "https://new.example.com"))
        try secondContext.save()

        let controller = SettingsPersistenceController()
        _ = try await controller.attach(
            context: firstContext,
            chatAPIKeyForPreset: { _ in "" },
            defaultHapticFeedbackEnabled: true,
            defaultAPIAdvancedSettings: .defaults
        )
        let reloaded = try await controller.attach(
            context: secondContext,
            chatAPIKeyForPreset: { _ in "" },
            defaultHapticFeedbackEnabled: true,
            defaultAPIAdvancedSettings: .defaults
        )

        XCTAssertTrue(controller.context === secondContext)
        XCTAssertEqual(reloaded?.loadedState.chatSettings.apiURL, "https://new.example.com")
        XCTAssertTrue(controller.entity === reloaded?.entity)
    }
}
