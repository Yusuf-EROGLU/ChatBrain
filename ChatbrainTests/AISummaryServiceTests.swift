import XCTest
@testable import Chatbrain

/// The flow of the summarizing service: cache → key → request → write back to cache.
/// No test reaches the real network or touches the real Keychain slot.
@MainActor
final class AISummaryServiceTests: XCTestCase {
    private let keychainService = "com.yusuf.chatbrain.tests.summary"
    private var directory: URL!
    private var cache: SessionCache!
    private var settings: AppSettings!
    private var defaultsSuite: String!

    private let session = SessionFactory.make(id: "session-1", title: "A session")
    private var turns: [TranscriptTurn] {
        [TranscriptTurn(id: 0, kind: .prompt, text: "a question", timestamp: nil)]
    }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-ai-tests-\(UUID().uuidString)", isDirectory: true)
        cache = try XCTUnwrap(SessionCache.open(directory: directory))

        defaultsSuite = "chatbrain-ai-tests-\(UUID().uuidString)"
        settings = AppSettings(
            defaults: UserDefaults(suiteName: defaultsSuite)!,
            keychainService: keychainService
        )
        try? KeychainStore.delete(service: keychainService)
    }

    override func tearDown() {
        try? KeychainStore.delete(service: keychainService)
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
        cache = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeService(responses: [RecordingTransport.Response]) -> (AISummaryService, RecordingTransport) {
        let transport = RecordingTransport(responses: responses)
        let service = AISummaryService(
            cache: cache,
            client: AnthropicClient(transport: transport),
            settings: settings
        )
        return (service, transport)
    }

    private func okResponse(_ text: String) -> RecordingTransport.Response {
        .init(status: 200, json: #"{"content":[{"type":"text","text":"\#(text)"}]}"#)
    }

    // MARK: - With no key

    /// The key requirement: with no key, **no network request goes out at all**.
    func testNoKeyMeansNoRequestAndNeedsKeyState() async {
        let (service, transport) = makeService(responses: [okResponse("should not happen")])

        service.summarize(session: session, turns: turns)
        await service.waitForCompletionForTesting()

        XCTAssertEqual(service.state, .needsKey)
        XCTAssertEqual(transport.requestCount, 0, "anahtar yokken istek gitmemeli")
    }

    /// When a session is opened (`prepare`) no request must go out under any circumstances.
    func testPrepareNeverSendsARequest() async {
        try? settings.saveAPIKey("sk-ant-TEST")
        let (service, transport) = makeService(responses: [okResponse("should not happen")])

        service.prepare(session: session, turns: turns)
        XCTAssertEqual(transport.requestCount, 0)
        XCTAssertEqual(service.state, .idle)
    }

    // MARK: - Success path and cache

    func testSuccessStoresSummaryInCache() async throws {
        try settings.saveAPIKey("sk-ant-TEST")
        let (service, transport) = makeService(responses: [okResponse("The generated summary.")])

        service.summarize(session: session, turns: turns)
        await service.waitForCompletionForTesting()

        guard case .ready(let summary) = service.state else {
            return XCTFail("expected .ready, got \(service.state)")
        }
        XCTAssertEqual(summary.text, "The generated summary.")
        XCTAssertEqual(summary.model, SummaryModel.default.rawValue)
        XCTAssertEqual(transport.requestCount, 1)
        XCTAssertEqual(cache.aiSummaryCount(), 1)
    }

    /// The second call must come from the cache — so no money is spent twice.
    func testSecondCallHitsCacheWithoutRequest() async throws {
        try settings.saveAPIKey("sk-ant-TEST")
        let (first, firstTransport) = makeService(responses: [okResponse("Produced once.")])
        first.summarize(session: session, turns: turns)
        await first.waitForCompletionForTesting()
        XCTAssertEqual(firstTransport.requestCount, 1)

        // A new service on the same cache: no request must go out.
        let (second, secondTransport) = makeService(responses: [okResponse("gitmemeli")])
        second.summarize(session: session, turns: turns)
        await second.waitForCompletionForTesting()

        guard case .ready(let summary) = second.state else {
            return XCTFail("expected .ready, got \(second.state)")
        }
        XCTAssertEqual(summary.text, "Produced once.")
        XCTAssertEqual(secondTransport.requestCount, 0, "no request must go out when the cache has it")
    }

    /// `prepare` must also show the cached summary without sending a request.
    func testPrepareShowsCachedSummary() async throws {
        try settings.saveAPIKey("sk-ant-TEST")
        let (first, _) = makeService(responses: [okResponse("The cached one.")])
        first.summarize(session: session, turns: turns)
        await first.waitForCompletionForTesting()

        let (second, transport) = makeService(responses: [])
        second.prepare(session: session, turns: turns)

        guard case .ready(let summary) = second.state else {
            return XCTFail("expected .ready, got \(second.state)")
        }
        XCTAssertEqual(summary.text, "The cached one.")
        XCTAssertEqual(transport.requestCount, 0)
    }

    /// When the input changes the summary goes stale; `force` regenerates it.
    func testChangedInputAllowsRegeneration() async throws {
        try settings.saveAPIKey("sk-ant-TEST")
        let (first, _) = makeService(responses: [okResponse("The old summary.")])
        first.summarize(session: session, turns: turns)
        await first.waitForCompletionForTesting()

        // A new prompt was added to the session → the fingerprint changed.
        let newTurns = turns + [
            TranscriptTurn(id: 1, kind: .prompt, text: "a new question", timestamp: nil),
        ]
        let (second, transport) = makeService(responses: [okResponse("The new summary.")])
        second.summarize(session: session, turns: newTurns)
        await second.waitForCompletionForTesting()

        guard case .ready(let summary) = second.state else {
            return XCTFail("expected .ready, got \(second.state)")
        }
        XCTAssertEqual(summary.text, "The new summary.")
        XCTAssertEqual(transport.requestCount, 1, "it must be regenerated when the input changes")
        XCTAssertEqual(cache.aiSummaryCount(), 1, "only one row must remain for the same session")
    }

    /// Even with a changed input the old summary keeps showing (stale info beats a blank panel).
    func testStaleSummaryIsStillShownByPrepare() async throws {
        try settings.saveAPIKey("sk-ant-TEST")
        let (first, _) = makeService(responses: [okResponse("A summary that will go stale.")])
        first.summarize(session: session, turns: turns)
        await first.waitForCompletionForTesting()

        let newTurns = turns + [
            TranscriptTurn(id: 1, kind: .prompt, text: "a new question", timestamp: nil),
        ]
        let (second, transport) = makeService(responses: [])
        second.prepare(session: session, turns: newTurns)

        guard case .ready(let summary) = second.state else {
            return XCTFail("a stale summary must still be shown, got \(second.state)")
        }
        XCTAssertEqual(summary.text, "A summary that will go stale.")
        XCTAssertEqual(transport.requestCount, 0)
    }

    // MARK: - Errors

    func testUnauthorizedIsNotRetryable() async throws {
        try settings.saveAPIKey("sk-ant-GECERSIZ")
        let (service, _) = makeService(responses: [
            .init(status: 401, json: #"{"error":{"message":"invalid"}}"#),
        ])

        service.summarize(session: session, turns: turns)
        await service.waitForCompletionForTesting()

        guard case .failed(_, let retryable) = service.state else {
            return XCTFail("expected .failed, got \(service.state)")
        }
        XCTAssertFalse(retryable)
        XCTAssertEqual(cache.aiSummaryCount(), 0, "an error must not be written to the cache")
    }

    func testOverloadedIsRetryable() async throws {
        try settings.saveAPIKey("sk-ant-TEST")
        let (service, _) = makeService(responses: [
            .init(status: 529, json: #"{"error":{"message":"Overloaded"}}"#),
        ])

        service.summarize(session: session, turns: turns)
        await service.waitForCompletionForTesting()

        guard case .failed(_, let retryable) = service.state else {
            return XCTFail("expected .failed, got \(service.state)")
        }
        XCTAssertTrue(retryable)
    }

    // MARK: - Digest size

    func testDigestSizeIsReported() async throws {
        let (service, _) = makeService(responses: [])
        service.prepare(session: session, turns: turns)
        XCTAssertGreaterThan(service.lastDigestBytes, 0)
        XCTAssertLessThanOrEqual(service.lastDigestBytes, SessionDigest.byteLimit)
    }
}
