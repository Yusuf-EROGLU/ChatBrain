import Foundation
import Observation

/// The state of the AI summary.
enum AISummaryState: Equatable {
    /// Not requested yet.
    case idle
    /// A summary is ready in the cache.
    case ready(AISummary)
    case running
    case failed(String, retryable: Bool)
    /// No key — the user should be pointed at Settings.
    case needsKey
}

/// Produces and caches an AI summary per session.
///
/// **It only runs on an explicit user action.** There is no bulk or automatic summarizing:
/// fragments of 148 sessions' transcripts never go to the API silently. Each session has its
/// own "Summarize" button in the panel, and because the result is cached, a second request is
/// never sent.
@Observable
@MainActor
final class AISummaryService {
    static let shared = AISummaryService()

    private(set) var state: AISummaryState = .idle
    /// Input size of the most recent summary — for diagnostics and transparency.
    private(set) var lastDigestBytes = 0

    private let cache: SessionCache?
    private let client: AnthropicClient
    private let settings: AppSettings
    private var task: Task<Void, Never>?

    /// `settings` defaults to `nil` rather than to `.shared`.
    ///
    /// A default argument is evaluated in the **caller's** isolation, not the initialiser's, so
    /// naming a `@MainActor` singleton there is an error in the Swift 6 language mode. Resolving it
    /// inside the body — which is on the main actor, like the whole type — says the same thing and
    /// stays correct. `cache` and `client` are fine as they are: both are nonisolated.
    init(
        cache: SessionCache? = SessionCache.open(),
        client: AnthropicClient = AnthropicClient(),
        settings: AppSettings? = nil
    ) {
        self.cache = cache
        self.client = client
        self.settings = settings ?? .shared
    }

    /// Called when a session is opened: it **sends no request**, it only checks the cache.
    func prepare(session: SessionSummary, turns: [TranscriptTurn]) {
        task?.cancel()
        task = nil

        let digest = SessionDigest(session: session, turns: turns)
        lastDigestBytes = digest.byteCount

        if let cached = cache?.aiSummary(for: session.id, matching: digest.fingerprint) {
            state = .ready(cached)
        } else if let stale = cache?.aiSummary(for: session.id) {
            // The input changed: we keep showing the old summary, but the user can
            // regenerate it so the staleness is visible.
            state = .ready(stale)
        } else {
            state = .idle
        }
    }

    /// When the user presses "Summarize".
    func summarize(session: SessionSummary, turns: [TranscriptTurn], force: Bool = false) {
        guard task == nil else { return }

        let digest = SessionDigest(session: session, turns: turns)
        lastDigestBytes = digest.byteCount

        if !force, let cached = cache?.aiSummary(for: session.id, matching: digest.fingerprint) {
            state = .ready(cached)
            return
        }

        guard let apiKey = settings.readAPIKey() else {
            state = .needsKey
            return
        }

        state = .running
        let model = settings.model
        let client = self.client
        let cache = self.cache

        task = Task {
            defer { self.task = nil }
            do {
                let text = try await client.summarize(digest: digest, model: model, apiKey: apiKey)
                let summary = AISummary(
                    sessionId: session.id,
                    text: text,
                    model: model.rawValue,
                    createdAt: Date(),
                    inputFingerprint: digest.fingerprint
                )
                try? cache?.storeAISummary(summary)
                guard !Task.isCancelled else { return }
                self.state = .ready(summary)
            } catch let error as AnthropicError {
                guard !Task.isCancelled else { return }
                self.state = error == .missingKey
                    ? .needsKey
                    : .failed(error.localizedDescription, retryable: error.isRetryable)
            } catch {
                guard !Task.isCancelled else { return }
                self.state = .failed(error.localizedDescription, retryable: true)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if state == .running { state = .idle }
    }

    // MARK: - Test hooks

    #if DEBUG
    func waitForCompletionForTesting() async {
        await task?.value
    }
    #endif
}
