import XCTest
@testable import Chatbrain

/// The Keychain tests use **a separate service name**; the user's real API key slot
/// (`com.yusuf.chatbrain.anthropic`) is never touched.
final class KeychainStoreTests: XCTestCase {
    private let service = "com.yusuf.chatbrain.tests"
    private let account = "test-key"

    /// A CI runner may have no usable login keychain, in which case every one of these fails for a
    /// reason that has nothing to do with the code. Probed once: if a write cannot be made at all,
    /// the whole class skips rather than reporting a false failure.
    override func setUpWithError() throws {
        do {
            try KeychainStore.save("probe", service: service, account: "availability-probe")
            try? KeychainStore.delete(service: service, account: "availability-probe")
        } catch {
            throw XCTSkip("no usable keychain in this environment: \(error.localizedDescription)")
        }
        try? KeychainStore.delete(service: service, account: account)
    }

    override func tearDown() {
        try? KeychainStore.delete(service: service, account: account)
    }

    func testSaveAndRead() throws {
        try KeychainStore.save("sk-ant-example-value", service: service, account: account)
        XCTAssertEqual(KeychainStore.read(service: service, account: account), "sk-ant-example-value")
        XCTAssertTrue(KeychainStore.hasKey(service: service, account: account))
    }

    func testReadReturnsNilWhenAbsent() {
        XCTAssertNil(KeychainStore.read(service: service, account: account))
        XCTAssertFalse(KeychainStore.hasKey(service: service, account: account))
    }

    /// A second save must update the existing item, not add another one.
    func testSaveOverwritesExistingValue() throws {
        try KeychainStore.save("first", service: service, account: account)
        try KeychainStore.save("second", service: service, account: account)
        XCTAssertEqual(KeychainStore.read(service: service, account: account), "second")
    }

    func testDeleteRemovesValue() throws {
        try KeychainStore.save("to-be-deleted", service: service, account: account)
        try KeychainStore.delete(service: service, account: account)
        XCTAssertNil(KeychainStore.read(service: service, account: account))
    }

    /// Deleting an item that does not exist must not throw.
    func testDeleteIsIdempotent() {
        XCTAssertNoThrow(try KeychainStore.delete(service: service, account: account))
        XCTAssertNoThrow(try KeychainStore.delete(service: service, account: account))
    }

    /// Saving an empty or whitespace-only value means deleting the item — clearing the field in
    /// Settings and saving removes the key.
    func testSavingEmptyValueDeletesKey() throws {
        try KeychainStore.save("a-key", service: service, account: account)
        try KeychainStore.save("   ", service: service, account: account)
        XCTAssertNil(KeychainStore.read(service: service, account: account))
    }

    func testWhitespaceIsTrimmed() throws {
        try KeychainStore.save("  sk-ant-padded  \n", service: service, account: account)
        XCTAssertEqual(KeychainStore.read(service: service, account: account), "sk-ant-padded")
    }

    // MARK: - Together with settings

    @MainActor
    func testSettingsReflectsKeyPresence() throws {
        let defaults = UserDefaults(suiteName: "chatbrain-tests-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults, keychainService: service)

        XCTAssertFalse(settings.hasAPIKey)
        try settings.saveAPIKey("sk-ant-abc")
        XCTAssertTrue(settings.hasAPIKey)
        XCTAssertEqual(settings.readAPIKey(), "sk-ant-abc")

        try settings.deleteAPIKey()
        XCTAssertFalse(settings.hasAPIKey)
        XCTAssertNil(settings.readAPIKey())
    }

    @MainActor
    func testModelChoicePersists() {
        let suite = "chatbrain-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults, keychainService: service)
        XCTAssertEqual(settings.model, .default)

        settings.model = .haiku
        // A fresh instance must read the same value.
        XCTAssertEqual(AppSettings(defaults: defaults, keychainService: service).model, .haiku)
    }

    @MainActor
    func testDefaultModelIsSonnet() {
        XCTAssertEqual(SummaryModel.default, .sonnet)
        XCTAssertEqual(SummaryModel.allCases.count, 3)
    }
}
