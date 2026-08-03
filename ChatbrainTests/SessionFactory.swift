import Foundation
@testable import Chatbrain

/// Builds a `SessionSummary` with sensible defaults for tests.
enum SessionFactory {
    static func make(
        id: String = UUID().uuidString,
        projectPath: String? = "/Users/test/Desktop/Project",
        projectLabel: String = "Project",
        transcriptURL: URL? = URL(fileURLWithPath: "/tmp/session.jsonl"),
        title: String = "A session",
        titleSource: TitleSource = .ai,
        firstPrompt: String? = "first prompt",
        lastPrompt: String? = "last prompt",
        awaySummary: String? = nil,
        promptCount: Int = 3,
        assistantTextCount: Int = 5,
        totalDurationMs: Int = 0,
        gitBranch: String? = nil,
        claudeVersions: [String] = ["2.1.220"],
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        isArchive: Bool = false,
        isPartialScan: Bool = false,
        live: LiveSessionInfo? = nil,
        isFavorite: Bool = false,
        fileSize: Int64? = 1024,
        fileModified: Date? = nil
    ) -> SessionSummary {
        var summary = SessionSummary(
            id: id,
            projectPath: projectPath,
            projectLabel: projectLabel,
            transcriptURL: transcriptURL,
            title: title,
            titleSource: titleSource,
            firstPrompt: firstPrompt,
            lastPrompt: lastPrompt,
            awaySummary: awaySummary,
            promptCount: promptCount,
            assistantTextCount: assistantTextCount,
            totalDurationMs: totalDurationMs,
            gitBranch: gitBranch,
            claudeVersions: claudeVersions,
            startedAt: startedAt,
            endedAt: endedAt,
            isArchive: isArchive,
            isPartialScan: isPartialScan,
            live: live,
            isFavorite: isFavorite,
            fileSize: fileSize,
            fileModified: fileModified
        )
        summary.rebuildSearchBlob()
        return summary
    }

    /// An archive session: no transcript.
    static func archive(id: String = UUID().uuidString, endedAt: Date, promptCount: Int = 4) -> SessionSummary {
        make(
            id: id,
            transcriptURL: nil,
            titleSource: .history,
            promptCount: promptCount,
            endedAt: endedAt,
            isArchive: true,
            fileSize: nil
        )
    }

    static func live(busy: Bool, sessionId: String = UUID().uuidString) -> LiveSessionInfo {
        LiveSessionInfo(
            pid: 1,
            sessionId: sessionId,
            cwd: "/Users/test/Desktop/Project",
            status: busy ? "busy" : "idle",
            name: "project-ab",
            startedAt: nil,
            version: "2.1.220"
        )
    }

    /// A fixed moment on a fixed calendar — so tests never depend on the machine's clock.
    static func date(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 12, _ minute: Int = 0,
        calendar: Calendar = SessionGrouper.defaultCalendar()
    ) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)!
    }
}
