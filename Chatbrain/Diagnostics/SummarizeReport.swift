import Foundation

/// `--summarize <id-prefix>`: makes a **real** API call with the stored key.
///
/// `--apitest` verifies everything without reaching the network; this mode covers the one
/// remaining piece, the live call. With no key nothing is sent, and the mode says so and exits.
enum SummarizeReport {
    static func run(paths: ClaudePaths = .default, sessionIdPrefix: String?) -> Never {
        guard paths.rootExists else {
            print("~/.claude not found: \(paths.root.path)")
            exit(1)
        }
        guard let prefix = sessionIdPrefix, !prefix.isEmpty else {
            print("Usage: --summarize <session-id-prefix>")
            print("To see session identifiers: --rows or --dump")
            exit(2)
        }

        let index = SessionIndexBuilder.build(paths: paths, cache: SessionCache.open())
        guard let session = index.sessions.first(where: { $0.id.hasPrefix(prefix) }) else {
            print("No matching session: \(prefix)")
            exit(1)
        }

        var turns: [TranscriptTurn] = []
        if let url = session.transcriptURL,
           let parsed = try? TranscriptParser.parseAdaptively(url: url, options: .detail) {
            turns = parsed.turns
        } else if let history = HistoryIndex.loadSession(session.id, url: paths.historyFile) {
            turns = history.prompts.enumerated().map { offset, prompt in
                TranscriptTurn(id: offset, kind: .prompt, text: prompt.text, timestamp: prompt.timestamp)
            }
        }

        let digest = SessionDigest(session: session, turns: turns)
        let model = AppSettings.storedModel()

        print("session: \(session.shortId)  \(session.title)")
        print("model  : \(model.rawValue)")
        print("digest : \(digest.byteCount) bytes")

        guard let apiKey = KeychainStore.read() else {
            print("")
            print("No stored API key — NO REQUEST WAS SENT.")
            print("You can enter the key from the app's Settings screen.")
            exit(3)
        }
        print("key    : read from the Keychain (\(apiKey.prefix(7))…)")
        print("")

        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<String, Error>!
        let clock = DispatchTime.now()

        Task.detached {
            do {
                let text = try await AnthropicClient().summarize(
                    digest: digest, model: model, apiKey: apiKey
                )
                outcome = .success(text)
            } catch {
                outcome = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000

        switch outcome! {
        case .success(let text):
            print(String(format: "=== AI SUMMARY (%.0f ms) ===", elapsed))
            print(text)

            if let cache = SessionCache.open() {
                try? cache.storeAISummary(AISummary(
                    sessionId: session.id,
                    text: text,
                    model: model.rawValue,
                    createdAt: Date(),
                    inputFingerprint: digest.fingerprint
                ))
                let cached = cache.aiSummary(for: session.id, matching: digest.fingerprint)
                print("")
                print("cache  : \(cached != nil ? "written, a second call will not be made" : "COULD NOT BE WRITTEN")")
            }
            exit(0)
        case .failure(let error):
            print("=== ERROR ===")
            print(error.localizedDescription)
            exit(1)
        }
    }
}
