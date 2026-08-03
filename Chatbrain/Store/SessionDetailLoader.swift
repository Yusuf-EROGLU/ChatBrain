import Foundation
import Observation

/// Parses a session's detail in the background.
///
/// The largest transcript measured is 6.6 MB and a full parse takes ~250 ms; doing that on the
/// main thread would freeze the panel. So loading always happens in the background and the
/// result is published on the main actor.
@Observable
@MainActor
final class SessionDetailLoader {
    enum State {
        case loading
        case loaded(SessionDetail)
        case failed(String)
    }

    private(set) var state: State = .loading

    private let paths: ClaudePaths

    init(paths: ClaudePaths = .default) {
        self.paths = paths
    }

    func load(_ session: SessionSummary) {
        state = .loading
        let paths = self.paths

        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.buildDetail(for: session, paths: paths)
            }.value
            self.state = outcome
        }
    }

    /// Runs away from the main thread, which is why it is `nonisolated`.
    private nonisolated static func buildDetail(for session: SessionSummary, paths: ClaudePaths) -> State {
        let clock = DispatchTime.now()

        guard let url = session.transcriptURL else {
            // Archive session: the transcript was deleted, so the flow is built from
            // `history.jsonl`.
            return .loaded(archiveDetail(for: session, paths: paths, clock: clock))
        }

        do {
            let parsed = try TranscriptParser.parseAdaptively(url: url, options: .detail)
            var detail = SessionDetail(session: session)
            detail.turns = parsed.turns
            detail.summary = LocalSummarizer.summarize(session: session, turns: parsed.turns)
            detail.turnCount = parsed.turnCount
            detail.compactBoundaryCount = parsed.compactBoundaryCount
            detail.apiErrorCount = parsed.apiErrorCount
            detail.claudeVersions = parsed.versions
            detail.isPartial = parsed.isPartialScan
            detail.loadDuration = elapsed(since: clock)
            return .loaded(detail)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private nonisolated static func archiveDetail(
        for session: SessionSummary,
        paths: ClaudePaths,
        clock: DispatchTime
    ) -> SessionDetail {
        var detail = SessionDetail(session: session)
        let history = HistoryIndex.loadSession(session.id, url: paths.historyFile)

        // `history.jsonl` carries a timestamp for every entry; it is propagated so the flow
        // can show times.
        if let history {
            detail.turns = history.prompts.enumerated().map { offset, prompt in
                TranscriptTurn(id: offset, kind: .prompt, text: prompt.text, timestamp: prompt.timestamp)
            }
        } else {
            detail.turns = [session.firstPrompt, session.lastPrompt]
                .compactMap { $0 }
                .enumerated()
                .map { TranscriptTurn(id: $0.offset, kind: .prompt, text: $0.element, timestamp: nil) }
        }
        detail.summary = LocalSummarizer.summarize(session: session, turns: detail.turns)
        detail.claudeVersions = session.claudeVersions
        detail.loadDuration = elapsed(since: clock)
        return detail
    }

    private nonisolated static func elapsed(since clock: DispatchTime) -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000_000
    }
}
