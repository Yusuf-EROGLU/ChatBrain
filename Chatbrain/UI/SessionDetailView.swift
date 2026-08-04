import AppKit
import SwiftUI

/// The detail of one session: summary, conversation flow and the ways back into a terminal.
struct SessionDetailView: View {
    let session: SessionSummary
    let onBack: () -> Void
    let onOpenSettings: () -> Void

    @State private var loader = SessionDetailLoader()
    @State private var copiedCommand = false
    @Environment(AISummaryService.self) private var aiSummary
    @Environment(SessionStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .task(id: session.id) {
            loader.load(session)
        }
        .onDisappear { aiSummary.cancel() }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .accessibilityHidden(true)
                            .font(.system(size: 10, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 11))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Spacer()

                Button {
                    store.beginRename(session.id)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Rename this session")
                .accessibilityLabel("Rename this session")
                .padding(.trailing, 2)

                if session.isRenamed {
                    Button {
                        store.resetName(for: session.id)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Reset to the original name")
                    .accessibilityLabel("Reset to the original name")
                    .padding(.trailing, 2)
                }

                Button {
                    store.toggleFavorite(session.id)
                } label: {
                    Image(systemName: session.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 12))
                        .foregroundStyle(session.isFavorite ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.plain)
                .help(session.isFavorite ? "Remove from favorites" : "Add to favorites")
                .accessibilityLabel("Favorite")
                .accessibilityValue(session.isFavorite ? "on" : "off")
                .padding(.trailing, 2)

                SessionStatusDot(kind: SessionRowPresentation.statusKind(for: session))
                    .accessibilityHidden(true)
                Text(statusLabel)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Status: \(statusLabel)")
            }

            if store.isRenaming(session.id) {
                DetailRenameField()
            } else {
                Text(session.displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            if session.isRenamed {
                ClaudeCodeNameRow(session: session)
            }

            Text(metadataLine)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var statusLabel: String {
        if let live = session.live { return live.isBusy ? "working" : "open" }
        return session.isArchive ? "archived" : "transcript available"
    }

    private var metadataLine: String {
        var parts: [String] = [session.projectPath ?? session.projectLabel]
        if let branch = session.gitBranch { parts.append(branch) }
        if let range = timeRange { parts.append(range) }
        if let duration = SessionRowPresentation.formattedDuration(session.totalDurationMs) {
            parts.append(duration)
        }
        return parts.joined(separator: " · ")
    }

    private var timeRange: String? {
        guard let started = session.startedAt else { return nil }
        let calendar = SessionGrouper.defaultCalendar()
        let full = SessionGrouper.formatter("d MMM HH:mm", calendar: calendar)

        guard let ended = session.endedAt, ended.timeIntervalSince(started) > 60 else {
            return full.string(from: started)
        }
        if calendar.isDate(started, inSameDayAs: ended) {
            let timeOnly = SessionGrouper.formatter("HH:mm", calendar: calendar)
            return "\(full.string(from: started)) – \(timeOnly.string(from: ended))"
        }
        return "\(full.string(from: started)) – \(full.string(from: ended))"
    }

    // MARK: - Body

    @ViewBuilder
    private var content: some View {
        switch loader.state {
        case .loading:
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Reading transcript…")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 22))
                    .foregroundStyle(.tertiary)
                Text("Couldn't read the transcript")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .loaded(let detail):
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !detail.summary.isEmpty {
                        SummaryCard(summary: detail.summary)
                    }
                    AISummarySection(
                        detail: detail,
                        onOpenSettings: onOpenSettings
                    )
                    ActionRow(detail: detail, copied: $copiedCommand)
                    PromptFlow(detail: detail)
                    FootNotes(detail: detail)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            // If a summary is already cached it is shown — this **sends no request**.
            .task(id: detail.session.id) {
                aiSummary.prepare(session: detail.session, turns: detail.turns)
            }
        }
    }
}

/// What Claude Code's own session list shows, alongside the name the user gave here.
///
/// Shown only when the session has been renamed, which is exactly when the two can differ. The
/// obvious expectation is that renaming here renames the session everywhere, so the detail view
/// states plainly that it does not.
private struct ClaudeCodeNameRow: View {
    let session: SessionSummary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "info.circle")
                .font(.system(size: 9))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .padding(.vertical, 3)
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.orange.opacity(0.10)))
    }

    private var text: String {
        guard let claudeName = session.claudeCodeTitle else {
            // No `custom-title` or `ai-title` in the transcript. For archive sessions there is no
            // transcript at all, so we genuinely cannot know what Claude Code shows.
            return session.isArchive
                ? "This name is only used in Chatbrain. The transcript is gone, so what Claude Code "
                    + "shows for this session is unknown."
                : "This name is only used in Chatbrain. Claude Code recorded no name of its own for "
                    + "this session."
        }
        return "This name is only used in Chatbrain. In Claude Code this session is still "
            + "“\(claudeName)”."
    }
}

/// Inline rename in the detail header. Shares `SessionStore`'s editing state with the list row,
/// so a rename started in either place is the same edit.
private struct DetailRenameField: View {
    @Environment(SessionStore.self) private var store
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(
                "Session name",
                text: Binding(get: { store.renameDraft }, set: { store.renameDraft = $0 })
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, weight: .semibold))
            .focused($isFocused)
            .onSubmit { store.commitRename() }
            .onExitCommand { store.cancelRename() }
            .onAppear { isFocused = true }
            .onChange(of: isFocused) { _, focused in
                if !focused { store.commitRename() }
            }

            Text("Enter to save · Esc to cancel · empty restores the original name")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - AI summary

/// The AI summary section.
///
/// A request only goes out when the user presses the button. With no key, no network request is
/// even constructed; the user is pointed at Settings instead.
private struct AISummarySection: View {
    let detail: SessionDetail
    let onOpenSettings: () -> Void

    @Environment(AISummaryService.self) private var service
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch service.state {
            case .ready(let summary):
                readyCard(summary)
            case .running:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Generating AI summary…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { service.cancel() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tint)
                }
            case .needsKey:
                noticeCard(
                    icon: "key",
                    text: "An AI summary needs an Anthropic API key.",
                    actionTitle: "Open Settings",
                    action: onOpenSettings
                )
            case .failed(let message, let retryable):
                noticeCard(
                    icon: "exclamationmark.triangle",
                    text: message,
                    actionTitle: retryable ? "Try again" : nil,
                    action: retryable ? summarize : nil
                )
            case .idle:
                summarizeButton
            }
        }
    }

    private var summarizeButton: some View {
        HStack(spacing: 6) {
            Button(action: summarize) {
                Label("Summarize with AI", systemImage: "sparkles")
                    .font(.system(size: 11))
            }
            .controlSize(.small)

            Text(settings.hasAPIKey
                 ? "\(settings.model.displayName) · ~\(max(1, service.lastDigestBytes / 1024)) KB will be sent"
                 : "key required")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            Spacer()
        }
    }

    private func readyCard(_ summary: AISummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9))
                Text("AI summary · \(modelName(summary.model))")
                    .font(.system(size: 9.5, weight: .semibold))
                    .textCase(.uppercase)
                Spacer()
                Button("regenerate") { service.summarize(session: detail.session, turns: detail.turns, force: true) }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tint)
            }
            .foregroundStyle(.secondary)

            Text(summary.text)
                .font(.system(size: 11.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.08)))
    }

    private func noticeCard(
        icon: String,
        text: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tint)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
    }

    private func summarize() {
        service.summarize(session: detail.session, turns: detail.turns)
    }

    private func modelName(_ raw: String) -> String {
        SummaryModel(rawValue: raw)?.displayName ?? raw
    }
}

// MARK: - Summary card

private struct SummaryCard: View {
    let summary: LocalSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9))
                Text(label)
                    .font(.system(size: 9.5, weight: .semibold))
                    .textCase(.uppercase)
            }
            .foregroundStyle(.secondary)

            Text(summary.text)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
    }

    /// The label says where the summary came from, so a derived summary is never mistaken for
    /// the recap Claude wrote itself.
    private var label: String {
        switch summary.source {
        case .recap: return "Claude's own recap"
        case .reply: return "from the last reply"
        case .prompts: return "from the prompts"
        case .none: return "summary"
        }
    }

    private var icon: String {
        switch summary.source {
        case .recap: return "text.quote"
        case .reply: return "arrow.turn.down.left"
        case .prompts: return "text.bubble"
        case .none: return "minus"
        }
    }
}

// MARK: - Actions

private struct ActionRow: View {
    let detail: SessionDetail
    @Binding var copied: Bool

    @Environment(SessionStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            buttons
            // The detail view has no subtitle to borrow, so the terminal notice gets its own
            // line here. Without it, a failed launch from this screen would be silent.
            if let message = terminalMessage {
                Label(message.text, systemImage: message.symbol)
                    .font(.system(size: 10.5))
                    .foregroundStyle(message.style)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var terminalMessage: (text: String, symbol: String, style: Color)? {
        switch store.notice(for: detail.session.id) {
        case .openingInTerminal(let app):
            return ("Opening in \(app)…", "terminal", .green)
        case .terminalLaunchFailed(let reason):
            return (reason, "exclamationmark.triangle", .red)
        case .sessionAlreadyOpen(let isBusy):
            // Reached by double-clicking the row and then opening details; the button beside this
            // message is the way through, and it says so itself.
            return (isBusy
                    ? "This session is running right now. Opening it again would give you a second window on the same transcript."
                    : "This session is already open in another window. Opening it again would give you a second window on the same transcript.",
                    "exclamationmark.circle", .orange)
        case .resumeCommandCopied, .renamedInChatbrainOnly, nil:
            return nil
        }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(detail.resumeCommand, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    copied = false
                }
            } label: {
                Label(copied ? "Copied" : "Copy resume command",
                      systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
            }
            .help(detail.resumeCommand)

            // The same thing a double click on the row does. It goes through the store rather
            // than the launcher directly, so a failure is reported the same way in both places.
            // `force` is safe here because the label states what a live session would get.
            Button {
                store.openInTerminal(for: detail.session.id, force: true)
            } label: {
                Label(detail.session.isLive
                      ? "Open a second window in \(TerminalLauncher.shared.appName)"
                      : "Open in \(TerminalLauncher.shared.appName)",
                      systemImage: "terminal")
                    .font(.system(size: 11))
            }
            .help(detail.session.isLive
                  ? "This session is already running. Runs: \(detail.resumeCommand)"
                  : "Runs: \(detail.resumeCommand)")

            if let path = detail.session.projectPath, FileManager.default.fileExists(atPath: path) {
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                } label: {
                    Label("Project", systemImage: "folder")
                        .font(.system(size: 11))
                }
                .help(path)
            }

            if let url = detail.session.transcriptURL, FileManager.default.fileExists(atPath: url.path) {
                Button {
                    NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
                } label: {
                    Label("Transcript", systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 11))
                }
                .help(url.path)
            }

            Spacer()
        }
        .controlSize(.small)
    }
}

// MARK: - Conversation flow

private struct PromptFlow: View {
    let detail: SessionDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text("What I asked")
                    .font(.system(size: 9.5, weight: .semibold))
                    .textCase(.uppercase)
                Text("\(detail.prompts.count)")
                    .font(.system(size: 9.5))
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)

            if detail.prompts.isEmpty {
                Text(detail.session.isArchive
                     ? "No prompt history was found for this session."
                     : "No human prompts were found in this session.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            ForEach(detail.prompts) { turn in
                PromptEntry(turn: turn, timeLabel: Self.clock(turn.timestamp))
            }

            if let reply = detail.lastReply {
                Divider()
                    .padding(.vertical, 2)
                Text("Claude's last reply")
                    .font(.system(size: 9.5, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Text(LocalSummarizer.leadingSentences(of: reply.text) ?? reply.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func clock(_ date: Date?) -> String? {
        guard let date else { return nil }
        return SessionGrouper.formatter("HH:mm", calendar: SessionGrouper.defaultCalendar())
            .string(from: date)
    }
}

private struct PromptEntry: View {
    let turn: TranscriptTurn
    let timeLabel: String?

    /// Long prompts shouldn't drown the flow; clicking expands the whole thing.
    private let collapsedLimit = 220
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 6) {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.5))
                    .frame(width: 2)
                    .padding(.vertical, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(displayText)
                        .font(.system(size: 11.5))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        if let timeLabel {
                            Text(timeLabel)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                        if isTruncatable {
                            Button(isExpanded ? "collapse" : "show all") {
                                isExpanded.toggle()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
    }

    private var isTruncatable: Bool { turn.text.count > collapsedLimit }

    private var displayText: String {
        guard isTruncatable, !isExpanded else { return turn.text }
        return TitleResolver.truncate(turn.text, to: collapsedLimit)
    }
}

// MARK: - Footnotes

private struct FootNotes: View {
    let detail: SessionDetail

    var body: some View {
        let notes = buildNotes()
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(notes, id: \.self) { note in
                    Text(note)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.top, 2)
        }
    }

    private func buildNotes() -> [String] {
        var notes: [String] = []
        if detail.isPartial {
            notes.append("Large file: only the head and tail were read, so the flow may be incomplete.")
        }
        if detail.session.isArchive {
            notes.append("Transcript deleted — the prompts come from history.jsonl, Claude's replies are gone.")
        }
        if detail.compactBoundaryCount > 0 {
            notes.append("The context was compacted \(detail.compactBoundaryCount) time(s).")
        }
        if detail.apiErrorCount > 0 {
            notes.append("\(detail.apiErrorCount) API error message(s) were skipped.")
        }
        if !detail.session.isRenamed, let claudeName = detail.session.claudeCodeTitle,
           claudeName != detail.session.displayTitle {
            // The shown title was derived (from the first prompt or the slug) rather than taken
            // from Claude Code, so the two differ and it is worth stating which is which.
            notes.append("Claude Code calls this session “\(claudeName)”.")
        }
        if !detail.claudeVersions.isEmpty {
            notes.append("Claude Code \(detail.claudeVersions.joined(separator: ", "))")
        }
        if detail.loadDuration > 0 {
            notes.append(String(format: "Transcript read in %.0f ms.", detail.loadDuration * 1000))
        }
        return notes
    }
}
