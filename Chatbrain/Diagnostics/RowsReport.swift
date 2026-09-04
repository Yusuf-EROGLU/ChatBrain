import Foundation

/// `--rows`: prints the list as the UI will show it.
///
/// It uses the very same `SessionGrouper` and `SessionRowPresentation` types, so the grouping
/// and row text seen here are identical to what appears in the panel.
enum RowsReport {
    static func run(paths: ClaudePaths = .default) -> Never {
        guard paths.rootExists else {
            print("~/.claude not found: \(paths.root.path)")
            exit(1)
        }

        var built = SessionIndexBuilder.build(paths: paths, cache: SessionCache.open())
        ProjectDisambiguator.stamp(&built.sessions)
        let index = built
        let groups = SessionGrouper().group(index.sessions)
        let timeLabel = SessionTimeLabel()
        let retention = TranscriptRetention.load(paths: paths)

        print("┌─────────────────────────────────────────────────────────────────────────┐")
        let favoriteCount = index.sessions.filter(\.isFavorite).count
        let expiringCount = index.sessions.filter {
            retention.expiry(of: $0, now: timeLabel.now)?.isSoon == true
        }.count
        print("│ 🔍 Search sessions                          [★ \(favoriteCount)] [⌛ \(expiringCount)] [Project ▾] │")
        print("├─────────────────────────────────────────────────────────────────────────┤")

        for group in groups {
            print("│")
            print("│  \(group.title.uppercased())  \(group.sessions.count)")
            for session in group.sessions {
                let row = SessionRowPresentation(session: session, timeLabel: timeLabel, retention: retention)
                let star = session.isFavorite ? "★" : " "
                let pencil = session.isRenamed ? "✎" : " "
                let title = pad(row.title, to: 49)
                let time = leftPad(row.timeLabel, to: 12)
                print("│  \(row.statusKind.symbol)\(star)\(pencil) \(title) \(time)")
                print("│    \(row.subtitle)")
            }
        }

        print("│")
        print("├─────────────────────────────────────────────────────────────────────────┤")
        let liveCount = index.sessions.filter(\.isLive).count
        print(String(
            format: "│ %d sessions · %d live · %.0f ms                           ⟳  ⚙  ⏻     │",
            index.sessions.count, liveCount, index.buildDuration * 1000
        ))
        print("└─────────────────────────────────────────────────────────────────────────┘")

        print("")
        print("=== GROUP SUMMARY ===")
        for group in groups {
            print("\(leftPad(String(group.sessions.count), to: 5)) × \(group.title)")
        }

        print("")
        print("=== ROW INTERACTION ===")
        print("click : copy the resume command")
        print("★     : toggle favorite")
        if let periodDays = retention.periodDays {
            print("⌛    : transcript is deleted within \(TranscriptRetention.warningDays) days "
                  + "(\(periodDays) days after last activity) — resuming it resets the clock")
        } else {
            print("⌛    : never shown — cleanupPeriodDays is 0, Claude Code deletes no transcripts")
        }
        print("✎     : renamed by the user (name stored in Chatbrain, not in ~/.claude)")
        print("⋯     : details, rename, project folder, reveal transcript, favorite")
        print("")
        print("example resume command:")
        if let first = index.sessions.first {
            print("  \(first.resumeCommand)")
        }

        print("")
        print("=== RENAMED (✎) ===")
        let renamed = index.sessions.filter(\.isRenamed)
        if renamed.isEmpty {
            print("(nothing renamed yet — ⋯ › Rename…)")
        }
        for session in renamed {
            print("✎ \(session.shortId)  \(session.displayTitle)")
            print("    derived title was: \(TitleResolver.truncate(session.title, to: 60))")
        }

        print("")
        print("=== FAVORITES (★) ===")
        let favorites = index.sessions.filter(\.isFavorite)
        if favorites.isEmpty {
            print("(no favorites yet — hover a row and click the star to add one)")
        }
        for session in favorites {
            print("★ \(session.shortId)  \(session.projectLabel)  \(TitleResolver.truncate(session.title, to: 60))")
        }

        print("")
        print("=== STATUS MARKER DISTRIBUTION ===")
        let byKind = Dictionary(grouping: index.sessions) {
            SessionRowPresentation.statusKind(for: $0)
        }
        for kind in [SessionRowPresentation.StatusKind.liveBusy, .liveIdle, .transcript, .archive] {
            let count = byKind[kind]?.count ?? 0
            if count > 0 { print("\(kind.symbol) \(label(for: kind)): \(count)") }
        }

        exit(0)
    }

    private static func label(for kind: SessionRowPresentation.StatusKind) -> String {
        switch kind {
        case .liveBusy: return "live, working"
        case .liveIdle: return "live, idle"
        case .transcript: return "transcript present"
        case .archive: return "archived"
        }
    }

    private static func pad(_ text: String, to width: Int) -> String {
        let truncated = TitleResolver.truncate(text, to: width)
        let padding = max(0, width - truncated.count)
        return truncated + String(repeating: " ", count: padding)
    }

    private static func leftPad(_ text: String, to width: Int) -> String {
        let padding = max(0, width - text.count)
        return String(repeating: " ", count: padding) + text
    }
}
