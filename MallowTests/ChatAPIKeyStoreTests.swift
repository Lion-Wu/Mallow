import Synchronization
import XCTest
@testable import Mallow

@MainActor
final class ChatAPIKeyStoreTests: XCTestCase {
    func testStoresTrimmedKeyUsingPresetScopedAccount() async throws {
        let presetID = UUID()
        let saved = Mutex<(value: String, service: String, account: String)?>(nil)
        let store = ChatAPIKeyStore(
            service: "test.service",
            loadString: { _, _ in nil },
            saveString: { value, service, account in
                XCTAssertFalse(Thread.isMainThread)
                saved.withLock { $0 = (value, service, account) }
                return .success(())
            },
            deleteString: { _, _ in .success(()) }
        )

        await store.save("  secret-token  ", for: presetID)

        let write = try XCTUnwrap(saved.withLock { $0 })
        XCTAssertEqual(write.value, "secret-token")
        XCTAssertEqual(write.service, "test.service")
        XCTAssertEqual(write.account, ChatAPIKeyStore.account(forChatServerPresetID: presetID))
    }

    func testEmptyKeyDeletesExistingPresetAccount() async throws {
        let presetID = UUID()
        let deleted = Mutex<(service: String, account: String)?>(nil)
        let store = ChatAPIKeyStore(
            service: "test.service",
            loadString: { _, _ in "existing-token" },
            saveString: { _, _, _ in
                XCTFail("empty API keys should delete instead of save")
                return .failure(KeychainStoreError(status: -1))
            },
            deleteString: { service, account in
                XCTAssertFalse(Thread.isMainThread)
                deleted.withLock { $0 = (service, account) }
                return .success(())
            }
        )

        await store.save("   ", for: presetID)

        let deletion = try XCTUnwrap(deleted.withLock { $0 })
        XCTAssertEqual(deletion.service, "test.service")
        XCTAssertEqual(deletion.account, ChatAPIKeyStore.account(forChatServerPresetID: presetID))
    }

    func testWriteReportsKeychainFailure() async {
        let presetID = UUID()
        let store = ChatAPIKeyStore(
            service: "test.service",
            loadString: { _, _ in nil },
            saveString: { _, _, _ in .failure(KeychainStoreError(status: -50)) },
            deleteString: { _, _ in .failure(KeychainStoreError(status: -50)) }
        )

        guard case .failed(let failure) = await store.write("new-token", for: presetID) else {
            return XCTFail("Expected a Keychain write failure")
        }
        XCTAssertTrue(
            failure.localizedDescription.hasPrefix(
                String(localized: "DATA_API_KEY_SAVE_FAILED", defaultValue: "The API key could not be saved.")
            )
        )
        XCTAssertEqual(
            failure.reason,
            KeychainStoreError(status: -50).localizedDescription
        )
    }
}
