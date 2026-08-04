import Foundation

/// A transport that records every request and never reaches the real network.
///
/// This is how we prove that no request is constructed when there is no key, and how error
/// mapping is exercised without spending real money.
final class RecordingTransport: HTTPTransport, @unchecked Sendable {
    struct Response {
        let status: Int
        let body: Data
        let headers: [String: String]

        init(status: Int, json: String, headers: [String: String] = [:]) {
            self.status = status
            body = Data(json.utf8)
            self.headers = headers
        }
    }

    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private var queued: [Response]

    init(responses: [Response]) {
        queued = responses
    }

    // `withLock` rather than `lock()` / `unlock()`: the bare calls are unavailable from an async
    // context (an error in the Swift 6 language mode) because nothing stops a suspension point
    // from landing between them. The closure form cannot suspend, so it stays correct.
    var requests: [URLRequest] {
        lock.withLock { _requests }
    }

    var requestCount: Int { requests.count }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let response = lock.withLock { () -> Response? in
            _requests.append(request)
            return queued.isEmpty ? nil : queued.removeFirst()
        }

        guard let response else {
            throw AnthropicError.network("no recorded responses left")
        }
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: response.status,
            httpVersion: "HTTP/1.1",
            headerFields: response.headers
        )!
        return (response.body, http)
    }
}

/// `--apitest`: verifies the AI summary path end to end **without reaching the real network**.
///
/// What it checks: that no request is constructed without a key, the request headers and body,
/// digest trimming, response decoding, error mapping (401/429/529/network) and the cache round
/// trip. For a real call there is `--summarize <id>`, which uses the user's key.
enum ApiTest {
    static func run(paths: ClaudePaths = .default) -> Never {
        var failures: [String] = []

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-apitest-\(getpid())", isDirectory: true)
        guard let cache = SessionCache.open(directory: directory) else {
            print("APITEST: FAILED — could not open the temporary cache")
            exit(1)
        }

        let session = sampleSession(paths: paths)
        let turns = sampleTurns(for: session, paths: paths)
        let digest = SessionDigest(session: session, turns: turns)

        // 1) Digest
        print("=== DIGEST ===")
        print("session     : \(session.shortId)  \(session.title)")
        print("prompts/turns: \(turns.filter { $0.kind == .prompt }.count) / \(turns.count)")
        print("size        : \(digest.byteCount) bytes  (limit \(SessionDigest.byteLimit))")
        print("fingerprint : \(digest.fingerprint.prefix(16))…")
        if digest.byteCount > SessionDigest.byteLimit {
            failures.append("the digest exceeded the limit: \(digest.byteCount) > \(SessionDigest.byteLimit)")
        }
        if digest.text.contains("```") {
            failures.append("a code block leaked into the digest")
        }
        print("")
        print("--- the first 400 characters of the digest ---")
        print(String(digest.text.prefix(400)))
        print("")

        // 2) With no key, no request must go out.
        print("=== WITH NO KEY ===")
        let silent = RecordingTransport(responses: [])
        let silentClient = AnthropicClient(transport: silent)
        let noKeyOutcome = await0 {
            try await silentClient.summarize(digest: digest, model: .sonnet, apiKey: nil)
        }
        print("outcome      : \(describe(noKeyOutcome))")
        print("request count: \(silent.requestCount)")
        if silent.requestCount != 0 {
            failures.append("\(silent.requestCount) requests were constructed with no key; there should be none")
        }
        if case .failure(let error) = noKeyOutcome, (error as? AnthropicError) == .missingKey {
            // expected
        } else {
            failures.append(".missingKey was expected when there is no key")
        }
        print("")

        // 3) Request construction
        print("=== REQUEST CONSTRUCTION ===")
        do {
            let request = try AnthropicClient.makeRequest(digest: digest, model: .haiku, apiKey: "sk-ant-TEST")
            print("URL          : \(request.url?.absoluteString ?? "-")")
            print("method       : \(request.httpMethod ?? "-")")
            for header in ["x-api-key", "anthropic-version", "content-type"] {
                let value = request.value(forHTTPHeaderField: header) ?? "MISSING"
                let shown = header == "x-api-key" ? String(value.prefix(7)) + "…" : value
                print("\(header.padding(toLength: 18, withPad: " ", startingAt: 0)): \(shown)")
            }

            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            print("model        : \(body["model"] as? String ?? "-")")
            print("max_tokens   : \(body["max_tokens"] as? Int ?? -1)")
            print("system length: \((body["system"] as? String)?.count ?? 0)")

            if request.url != AnthropicClient.endpoint { failures.append("wrong endpoint") }
            if request.value(forHTTPHeaderField: "anthropic-version") != AnthropicClient.apiVersion {
                failures.append("wrong anthropic-version header")
            }
            if body["model"] as? String != SummaryModel.haiku.rawValue {
                failures.append("the model was not written into the body correctly")
            }
            let messages = body["messages"] as? [[String: Any]] ?? []
            if messages.first?["content"] as? String != digest.text {
                failures.append("the digest was not written into the body correctly")
            }
        } catch {
            failures.append("could not construct the request: \(error.localizedDescription)")
        }
        print("")

        // 4) Response decoding and error mapping
        print("=== RESPONSE AND ERROR MAPPING ===")
        struct Case {
            let name: String
            let response: RecordingTransport.Response
            let expectation: String
        }
        let cases: [Case] = [
            Case(name: "200 success",
                 response: .init(status: 200, json: #"{"content":[{"type":"text","text":"Summary text."}]}"#),
                 expectation: "Summary text."),
            Case(name: "200 multiple blocks",
                 response: .init(status: 200, json: #"{"content":[{"type":"thinking","thinking":"x"},{"type":"text","text":"The real summary."}]}"#),
                 expectation: "The real summary."),
            Case(name: "200 empty content",
                 response: .init(status: 200, json: #"{"content":[]}"#),
                 expectation: "error: content field"),
            Case(name: "401 invalid key",
                 response: .init(status: 401, json: #"{"error":{"message":"invalid x-api-key"}}"#),
                 expectation: "error: 401"),
            Case(name: "429 rate limit",
                 response: .init(status: 429, json: #"{"error":{"message":"rate limit"}}"#, headers: ["retry-after": "30"]),
                 expectation: "error: 429, 30 s"),
            Case(name: "529 overloaded",
                 response: .init(status: 529, json: #"{"error":{"message":"Overloaded"}}"#),
                 expectation: "error: 529"),
            Case(name: "500 server",
                 response: .init(status: 500, json: #"{"error":{"message":"boom"}}"#),
                 expectation: "error: 500 boom"),
            Case(name: "200 malformed JSON",
                 response: .init(status: 200, json: "this is not JSON"),
                 expectation: "error: not JSON"),
        ]

        for testCase in cases {
            let transport = RecordingTransport(responses: [testCase.response])
            let client = AnthropicClient(transport: transport)
            let outcome = await0 {
                try await client.summarize(digest: digest, model: .sonnet, apiKey: "sk-ant-TEST")
            }
            print("\(testCase.name.padding(toLength: 22, withPad: " ", startingAt: 0)) → \(describe(outcome))")

            switch (testCase.response.status, outcome) {
            case (200, .success(let text)):
                if testCase.expectation.hasPrefix("error:") {
                    failures.append("\(testCase.name): an error was expected, got text")
                } else if text != testCase.expectation {
                    failures.append("\(testCase.name): expected \"\(testCase.expectation)\", got \"\(text)\"")
                }
            case (200, .failure) where testCase.expectation.hasPrefix("error:"):
                break
            case (401, .failure(let error)) where (error as? AnthropicError) == .unauthorized:
                break
            case (429, .failure(let error)) where (error as? AnthropicError) == .rateLimited(retryAfterSeconds: 30):
                break
            case (529, .failure(let error)) where (error as? AnthropicError) == .overloaded:
                break
            case (500, .failure(let error)):
                if case .server(let status, let message) = (error as? AnthropicError), status == 500, message == "boom" {
                    break
                }
                failures.append("\(testCase.name): .server(500, boom) was expected")
            default:
                failures.append("\(testCase.name): expected \(testCase.expectation), got \(describe(outcome))")
            }
        }

        // Network error: the response queue is left empty so the transport throws.
        let offline = RecordingTransport(responses: [])
        let offlineOutcome = await0 {
            try await AnthropicClient(transport: offline).summarize(
                digest: digest, model: .sonnet, apiKey: "sk-ant-TEST"
            )
        }
        print("\("no network".padding(toLength: 22, withPad: " ", startingAt: 0)) → \(describe(offlineOutcome))")
        if case .failure(let error) = offlineOutcome, case .network = (error as? AnthropicError) {
            // expected
        } else {
            failures.append("a network error must map to .network")
        }
        print("")

        // 5) Cache round trip
        print("=== CACHE ===")
        let summary = AISummary(
            sessionId: session.id,
            text: "A summary written to the cache.",
            model: SummaryModel.sonnet.rawValue,
            createdAt: Date(),
            inputFingerprint: digest.fingerprint
        )
        do {
            try cache.storeAISummary(summary)
        } catch {
            failures.append("could not write to the cache: \(error.localizedDescription)")
        }

        let sameFingerprint = cache.aiSummary(for: session.id, matching: digest.fingerprint)
        let otherFingerprint = cache.aiSummary(for: session.id, matching: "farkli-parmak-izi")
        let noFilter = cache.aiSummary(for: session.id)
        print("same fingerprint    : \(sameFingerprint != nil ? "found" : "NOT FOUND")")
        print("different fingerprint: \(otherFingerprint == nil ? "treated as stale (correct)" : "TREATED AS CURRENT")")
        print("unfiltered read     : \(noFilter != nil ? "found" : "NOT FOUND")")
        print("stored summaries    : \(cache.aiSummaryCount())")

        if sameFingerprint?.text != summary.text { failures.append("the summary read from the cache differs") }
        if otherFingerprint != nil { failures.append("a changed input must make the summary stale") }
        if noFilter == nil { failures.append("an unfiltered read must find the summary") }

        // A schema reset must not delete AI summaries — that data costs money to produce.
        let sessionsBefore = cache.sessionCount()
        try? cache.save(sessions: [session], documents: [], historyFingerprint: "x")
        print("after saving sessions: \(cache.aiSummaryCount()) summaries, \(cache.sessionCount()) sessions "
              + "(was \(sessionsBefore))")
        if cache.aiSummaryCount() != 1 {
            failures.append("the AI summary was deleted when the sessions were rewritten")
        }
        print("")

        // 6) Keychain
        print("=== KEYCHAIN ===")
        print("service       : \(KeychainStore.anthropicService)")
        print("stored key    : \(KeychainStore.hasKey() ? "present" : "none")")
        print("(the key is never read or printed; only its presence is checked)")

        try? FileManager.default.removeItem(at: directory)

        print("")
        if failures.isEmpty {
            print("APITEST: PASSED  (no real network request was sent)")
            exit(0)
        }
        print("APITEST: FAILED")
        for failure in failures { print("  ! \(failure)") }
        exit(1)
    }

    // MARK: - Helpers

    /// Picks the richest transcript session as the example; builds a synthetic one otherwise.
    private static func sampleSession(paths: ClaudePaths) -> SessionSummary {
        guard paths.rootExists else { return syntheticSession() }
        let sessions = SessionIndexBuilder.build(paths: paths).sessions
        return sessions.first { $0.transcriptURL != nil && $0.promptCount > 3 }
            ?? sessions.first
            ?? syntheticSession()
    }

    private static func syntheticSession() -> SessionSummary {
        var session = SessionSummary(
            id: "00000000-0000-0000-0000-000000000000",
            projectPath: "/tmp/example",
            projectLabel: "example",
            transcriptURL: nil,
            title: "Example session",
            titleSource: .prompt,
            firstPrompt: "first question",
            lastPrompt: "last question",
            awaySummary: nil,
            promptCount: 2,
            assistantTextCount: 1,
            totalDurationMs: 0,
            gitBranch: nil,
            claudeVersions: [],
            startedAt: nil,
            endedAt: nil,
            isArchive: true,
            isPartialScan: false,
            live: nil,
            fileSize: nil,
            fileModified: nil
        )
        session.rebuildSearchBlob()
        return session
    }

    private static func sampleTurns(for session: SessionSummary, paths: ClaudePaths) -> [TranscriptTurn] {
        guard let url = session.transcriptURL,
              let parsed = try? TranscriptParser.parseAdaptively(url: url, options: .detail)
        else { return [] }
        return parsed.turns
    }

    /// Awaits an `async` call synchronously — the diagnostic mode runs inside a run loop.
    private static func await0<T>(_ body: @escaping () async throws -> T) -> Result<T, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<T, Error>!
        Task.detached {
            do { outcome = .success(try await body()) } catch { outcome = .failure(error) }
            semaphore.signal()
        }
        semaphore.wait()
        return outcome
    }

    private static func describe<T>(_ result: Result<T, Error>) -> String {
        switch result {
        case .success(let value):
            return "\"\(value)\""
        case .failure(let error):
            return "error — \(error.localizedDescription)"
        }
    }
}
