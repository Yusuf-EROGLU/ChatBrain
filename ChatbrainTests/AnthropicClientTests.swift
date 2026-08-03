import XCTest
@testable import Chatbrain

/// Tests for the API path. None of them reach the real network — `RecordingTransport` is used.
final class AnthropicClientTests: XCTestCase {

    private func digest(prompts: [String] = ["first question", "ikinci soru"]) -> SessionDigest {
        let turns = prompts.enumerated().map {
            TranscriptTurn(id: $0.offset, kind: .prompt, text: $0.element, timestamp: nil)
        }
        return SessionDigest(session: SessionFactory.make(), turns: turns)
    }

    // MARK: - With no key, no request must go out

    func testMissingKeyMeansZeroRequests() async {
        let transport = RecordingTransport(responses: [])
        let client = AnthropicClient(transport: transport)

        do {
            _ = try await client.summarize(digest: digest(), model: .sonnet, apiKey: nil)
            XCTFail("it should have thrown")
        } catch {
            XCTAssertEqual(error as? AnthropicError, .missingKey)
        }
        XCTAssertEqual(transport.requestCount, 0, "no request must be constructed without a key")
    }

    func testEmptyKeyMeansZeroRequests() async {
        let transport = RecordingTransport(responses: [])
        do {
            _ = try await AnthropicClient(transport: transport)
                .summarize(digest: digest(), model: .sonnet, apiKey: "")
            XCTFail("it should have thrown")
        } catch {
            XCTAssertEqual(error as? AnthropicError, .missingKey)
        }
        XCTAssertEqual(transport.requestCount, 0)
    }

    // MARK: - Request construction

    func testRequestShape() throws {
        let request = try AnthropicClient.makeRequest(
            digest: digest(), model: .opus, apiKey: "sk-ant-TEST"
        )

        XCTAssertEqual(request.url, AnthropicClient.endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-ant-TEST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), AnthropicClient.apiVersion)
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")

        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any]
        )
        XCTAssertEqual(body["model"] as? String, "claude-opus-5")
        XCTAssertEqual(body["max_tokens"] as? Int, AnthropicClient.maxTokens)
        XCTAssertEqual(body["system"] as? String, AnthropicClient.systemPrompt)

        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        XCTAssertEqual(messages[0]["content"] as? String, digest().text)
    }

    /// The key must go only into the header, never into the body.
    func testApiKeyIsNotInRequestBody() throws {
        let request = try AnthropicClient.makeRequest(
            digest: digest(), model: .sonnet, apiKey: "sk-ant-SECRET"
        )
        let bodyText = String(data: try XCTUnwrap(request.httpBody), encoding: .utf8) ?? ""
        XCTAssertFalse(bodyText.contains("sk-ant-SECRET"))
    }

    // MARK: - Response decoding

    func testParsesTextBlocks() throws {
        let data = Data(#"{"content":[{"type":"text","text":"Summary."}]}"#.utf8)
        XCTAssertEqual(try AnthropicClient.parseText(from: data), "Summary.")
    }

    func testSkipsNonTextBlocks() throws {
        let data = Data(#"{"content":[{"type":"thinking","thinking":"inner"},{"type":"text","text":"The real one."}]}"#.utf8)
        XCTAssertEqual(try AnthropicClient.parseText(from: data), "The real one.")
    }

    func testJoinsMultipleTextBlocks() throws {
        let data = Data(#"{"content":[{"type":"text","text":"One."},{"type":"text","text":"Two."}]}"#.utf8)
        XCTAssertEqual(try AnthropicClient.parseText(from: data), "One.\nTwo.")
    }

    func testEmptyContentThrows() {
        XCTAssertThrowsError(try AnthropicClient.parseText(from: Data(#"{"content":[]}"#.utf8)))
        XCTAssertThrowsError(try AnthropicClient.parseText(from: Data(#"{}"#.utf8)))
        XCTAssertThrowsError(try AnthropicClient.parseText(from: Data("not JSON".utf8)))
    }

    // MARK: - Error mapping

    private func outcome(status: Int, json: String, headers: [String: String] = [:]) async -> Error? {
        let transport = RecordingTransport(responses: [
            .init(status: status, json: json, headers: headers),
        ])
        do {
            _ = try await AnthropicClient(transport: transport)
                .summarize(digest: digest(), model: .sonnet, apiKey: "sk-ant-TEST")
            return nil
        } catch {
            return error
        }
    }

    func testUnauthorizedMapping() async {
        for status in [401, 403] {
            let error = await outcome(status: status, json: #"{"error":{"message":"invalid"}}"#)
            XCTAssertEqual(error as? AnthropicError, .unauthorized, "status \(status)")
        }
    }

    func testRateLimitCarriesRetryAfter() async {
        let error = await outcome(
            status: 429,
            json: #"{"error":{"message":"rate limit"}}"#,
            headers: ["retry-after": "42"]
        )
        XCTAssertEqual(error as? AnthropicError, .rateLimited(retryAfterSeconds: 42))
    }

    func testRateLimitWithoutRetryAfter() async {
        let error = await outcome(status: 429, json: #"{"error":{"message":"rate limit"}}"#)
        XCTAssertEqual(error as? AnthropicError, .rateLimited(retryAfterSeconds: nil))
    }

    func testOverloadedMapping() async {
        let error = await outcome(status: 529, json: #"{"error":{"message":"Overloaded"}}"#)
        XCTAssertEqual(error as? AnthropicError, .overloaded)
    }

    func testServerErrorCarriesMessage() async {
        let error = await outcome(status: 500, json: #"{"error":{"message":"boom"}}"#)
        XCTAssertEqual(error as? AnthropicError, .server(status: 500, message: "boom"))
    }

    func testServerErrorWithoutMessage() async {
        let error = await outcome(status: 503, json: "{}")
        XCTAssertEqual(error as? AnthropicError, .server(status: 503, message: "no details"))
    }

    /// This is how the UI decides which errors get a "Try again" button.
    func testRetryability() {
        XCTAssertTrue(AnthropicError.rateLimited(retryAfterSeconds: nil).isRetryable)
        XCTAssertTrue(AnthropicError.overloaded.isRetryable)
        XCTAssertTrue(AnthropicError.network("x").isRetryable)
        XCTAssertTrue(AnthropicError.server(status: 500, message: "x").isRetryable)
        XCTAssertFalse(AnthropicError.missingKey.isRetryable)
        XCTAssertFalse(AnthropicError.unauthorized.isRetryable)
        XCTAssertFalse(AnthropicError.malformedResponse("x").isRetryable)
    }

    func testEveryErrorHasATurkishDescription() {
        let errors: [AnthropicError] = [
            .missingKey, .unauthorized, .rateLimited(retryAfterSeconds: 5), .rateLimited(retryAfterSeconds: nil),
            .overloaded, .server(status: 500, message: "x"), .network("x"), .malformedResponse("x"),
        ]
        for error in errors {
            let description = error.localizedDescription
            XCTAssertFalse(description.isEmpty)
            XCTAssertFalse(description.contains("The operation couldn"), "not localized: \(description)")
        }
    }

    // MARK: - Success path

    func testSuccessReturnsTextAndSendsExactlyOneRequest() async throws {
        let transport = RecordingTransport(responses: [
            .init(status: 200, json: #"{"content":[{"type":"text","text":"Single request."}]}"#),
        ])
        let text = try await AnthropicClient(transport: transport)
            .summarize(digest: digest(), model: .sonnet, apiKey: "sk-ant-TEST")

        XCTAssertEqual(text, "Single request.")
        XCTAssertEqual(transport.requestCount, 1)
    }
}
