import AppKit
import SwiftUI

/// Which screen the panel is showing.
enum PanelRoute: Equatable {
    case list
    /// The selection is held by identifier: when the background scan finishes the rows are
    /// replaced, and a copied `SessionSummary` would go stale.
    case detail(sessionId: String)
    case settings
}

/// The root of the menu bar panel. List, detail and settings swap places inside it.
struct MenuBarView: View {
    @Environment(SessionStore.self) private var store

    @State private var route: PanelRoute = .list

    private let panelWidth: CGFloat = 420
    private let panelHeight: CGFloat = 560

    var body: some View {
        VStack(spacing: 0) {
            switch route {
            case .settings:
                SettingsView { route = .list }
            case .detail(let sessionId):
                if let session = store.allSessions.first(where: { $0.id == sessionId }) {
                    SessionDetailView(
                        session: session,
                        onBack: { route = .list },
                        onOpenSettings: { route = .settings }
                    )
                } else {
                    // The session disappeared after a scan (the file may have been deleted).
                    Color.clear.onAppear { route = .list }
                }
            case .list:
                FilterBar()
                Divider()
                // Above the list rather than inside it, so scrolling never takes it away.
                NewSessionBar()
                listContent
            }
            Divider()
            FooterBar(onOpenSettings: { route = .settings })
        }
        .frame(width: panelWidth, height: panelHeight)
        .task { store.loadIfNeeded() }
        // Keyboard handling sits on the root so it works wherever focus happens to be inside the
        // panel. It applies to the list only: in the detail and settings screens there is no row to
        // move through, and stealing the arrow keys there would break scrolling.
        .onMoveCommand { direction in
            guard route == .list else { return }
            switch direction {
            case .up: store.moveSelection(by: -1)
            case .down: store.moveSelection(by: 1)
            default: break
            }
        }
        // `RenameField` has its own `onExitCommand`, and the innermost one wins, so Escape cancels
        // a rename in progress before it ever reaches this.
        .onExitCommand {
            guard route == .list else { return }
            store.escape()
        }
        .background {
            // Buttons rather than `keyboardShortcut` on the list itself: a shortcut needs a control
            // to hang from, and these must work without the list holding focus. Hidden, zero-size,
            // and disabled when nothing is selected so the keys stay inert.
            Group {
                Button("") {
                    if let id = store.selectedSession?.id { store.copyResumeCommand(for: id) }
                }
                .keyboardShortcut(.return, modifiers: [])

                Button("") {
                    if let id = store.selectedSession?.id { store.openInTerminal(for: id) }
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
            // Also disabled while an inline editor is open, so Return commits the rename in the
            // text field instead of being swallowed by the row's copy/open shortcut.
            .disabled(route != .list || store.selectedSession == nil || store.isInlineEditing)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var listContent: some View {
        switch store.state {
        case .idle, .loading:
            EmptyStateView(symbol: "hourglass", title: "Scanning sessions…", message: nil)
        case .claudeDirectoryMissing:
            EmptyStateView(
                symbol: "questionmark.folder",
                title: "~/.claude not found",
                message: "Claude Code doesn't seem to have run on this machine. Start a session, then hit Refresh."
            )
        case .failed(let message):
            EmptyStateView(symbol: "exclamationmark.triangle", title: "Read error", message: message)
        case .loaded:
            SessionList { route = .detail(sessionId: $0.id) }
        }
    }
}

// MARK: - Starting a new session

/// "New chat in <project>", shown only while a project filter is active.
///
/// It needs a folder to start a session in, and the only moment the app knows which folder the
/// user means is when they have picked one. Without a filter the list spans every project, so
/// there would be nothing to pass to `cd`.
private struct NewSessionBar: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        if let target = store.newSessionTarget {
            VStack(spacing: 0) {
                content(for: target)
                Divider()
            }
        }
    }

    @ViewBuilder
    private func content(for target: SessionStore.NewSessionTarget) -> some View {
        switch target.directories.count {
        case 0:
            // Still shown, disabled: silently hiding the button after a project was picked looks
            // like a bug, whereas a greyed-out row with a reason is an answer.
            label(for: target)
                .foregroundStyle(.tertiary)
                .help(target.hasMissingDirectory
                      ? "This project's folder is no longer on disk, so a session can't be started in it."
                      : "Chatbrain doesn't know this project's folder, so it can't start a session in it.")
        case 1:
            Button {
                store.startNewSession(in: target.directories[0])
            } label: {
                label(for: target)
            }
            .buttonStyle(.plain)
            .help("Runs: \(TerminalLauncher.newSessionCommand(in: target.directories[0]))")
        default:
            // Two projects can share a label when they sit in different parent folders, and
            // guessing between them would eventually open the wrong one.
            Menu {
                ForEach(target.directories, id: \.self) { directory in
                    Button(directory) { store.startNewSession(in: directory) }
                }
            } label: {
                label(for: target, suffix: " (\(target.directories.count) folders)")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
    }

    private func label(for target: SessionStore.NewSessionTarget, suffix: String = "") -> some View {
        HStack(spacing: 6) {
            Image(systemName: "plus.circle")
                .font(.system(size: 11))
            switch store.notice(for: .newSession) {
            case .openingInTerminal(let app):
                Text("Opening \(app)…")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            case .terminalLaunchFailed(let reason):
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            default:
                Text("New chat in \(target.projectLabel)\(suffix)")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(target.isAvailable
                            ? "New chat in \(target.projectLabel)"
                            : "New chat unavailable for \(target.projectLabel)")
        .accessibilityHint(target.isAvailable
                           ? "Opens a terminal in the project folder and starts a session"
                           : (target.hasMissingDirectory
                              ? "The project folder is no longer on disk"
                              : "Chatbrain does not know this project's folder"))
    }
}

// MARK: - List

private struct SessionList: View {
    @Environment(SessionStore.self) private var store
    let onOpenDetail: (SessionSummary) -> Void

    var body: some View {
        let groups = store.groupedSessions

        if groups.isEmpty {
            EmptyStateView(
                symbol: emptyStateSymbol,
                title: emptyStateTitle,
                message: emptyStateMessage
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.sessions) { session in
                                SessionListItem(
                                    session: session,
                                    timeLabel: timeLabel,
                                    retention: store.retention,
                                    onRowClick: { store.rowClicked(session.id, clickCount: $0) },
                                    onCopyResumeCommand: { store.copyResumeCommand(for: session.id) },
                                    // Picked from the menu, where the label spells out that a
                                    // live session gets a second window — so it goes through.
                                    onOpenInTerminal: { store.openInTerminal(for: session.id, force: true) },
                                    onOpenDetail: { onOpenDetail(session) },
                                    onToggleFavorite: { store.toggleFavorite(session.id) },
                                    onBeginRename: { store.beginRename(session.id) },
                                    onResetName: { store.resetName(for: session.id) },
                                    onChangeProjectFolder: { store.beginEditProjectFolder(session.id) },
                                    onResetProjectFolder: { store.resetProjectFolder(for: session.id) },
                                    notice: store.notice(for: session.id),
                                    isRenaming: store.isRenaming(session.id),
                                    isEditingProjectFolder: store.isEditingProjectFolder(session.id),
                                    isSelected: store.selectedSessionId == session.id
                                )
                                .id(session.id)
                            }
                        } header: {
                            GroupHeader(title: group.title, count: group.sessions.count)
                        }
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
            }
            .scrollContentBackground(.hidden)
        }
    }

    /// Built once so it isn't recreated for every row.
    private var timeLabel: SessionTimeLabel { SessionTimeLabel() }

    private var favoritesOnlyAndEmpty: Bool {
        store.showFavoritesOnly && store.favoriteSessions.isEmpty
    }

    private var liveOnlyAndEmpty: Bool {
        store.showLiveOnly && store.liveSessions.isEmpty
    }

    private var expiringOnlyAndEmpty: Bool {
        store.showExpiringOnly && store.expiringSessions.isEmpty
    }

    private var emptyStateSymbol: String {
        if favoritesOnlyAndEmpty { return "star" }
        if liveOnlyAndEmpty { return "moon.zzz" }
        if expiringOnlyAndEmpty { return "checkmark.shield" }
        return store.hasActiveFilter ? "line.3.horizontal.decrease.circle" : "tray"
    }

    private var emptyStateTitle: String {
        if favoritesOnlyAndEmpty { return "No favorites yet" }
        if liveOnlyAndEmpty { return "Nothing running" }
        if expiringOnlyAndEmpty { return "Nothing expiring" }
        return store.hasActiveFilter ? "No matching sessions" : "No sessions yet"
    }

    private var emptyStateMessage: String? {
        if favoritesOnlyAndEmpty {
            return "Hover a session and click the star to add it to your favorites."
        }
        if liveOnlyAndEmpty {
            return "No Claude Code session is open right now."
        }
        if expiringOnlyAndEmpty {
            return "No transcript is due for deletion in the next \(TranscriptRetention.warningDays) days."
        }
        return store.hasActiveFilter ? "Clear the filters and try again." : nil
    }
}

private struct GroupHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text("\(count)")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .background(.regularMaterial)
    }
}

// MARK: - Top bar

private struct FilterBar: View {
    @Environment(SessionStore.self) private var store
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                TextField("Search sessions", text: Binding(
                    get: { store.searchText },
                    set: { store.setSearchText($0) }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($isSearchFocused)
                .accessibilityLabel("Search sessions")
                // Typing is what the panel is opened for most often, so the caret starts here.
                .onAppear { isSearchFocused = true }
                // A filter change can hide the selected row; the keyboard must not act on a row
                // that is no longer on screen.
                .onChange(of: store.searchText) { _, _ in store.clearSelectionIfHidden() }
                if !store.searchText.isEmpty {
                    Button {
                        store.setSearchText("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))

            LiveFilterToggle()
            FavoritesFilterToggle()
            ExpiringFilterToggle()
            ProjectFilterMenu()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

/// The switch for showing only the sessions running right now.
///
/// Hidden when nothing is running: a control that can only ever empty the list is worse than no
/// control, and unlike favorites there is no way for the user to create one on demand.
private struct LiveFilterToggle: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        let count = store.liveSessions.count
        if count > 0 || store.showLiveOnly {
            Button {
                store.showLiveOnly.toggle()
            } label: {
                HStack(spacing: 3) {
                    Circle()
                        .fill(store.showLiveOnly ? Color.green : Color.green.opacity(0.7))
                        .frame(width: 6, height: 6)
                    Text("\(count)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                }
                .foregroundStyle(store.showLiveOnly ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(store.showLiveOnly ? Color.green.opacity(0.15) : .clear)
                )
            }
            .buttonStyle(.plain)
            .help(store.showLiveOnly
                  ? "Show all sessions"
                  : (count == 1 ? "Show the running session only" : "Show the \(count) running sessions only"))
            .accessibilityLabel("Show running sessions only")
            .accessibilityValue(store.showLiveOnly ? "on, \(count) running" : "off, \(count) running")
        }
    }
}

/// The switch for showing favorites only.
private struct FavoritesFilterToggle: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        Button {
            store.showFavoritesOnly.toggle()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: store.showFavoritesOnly ? "star.fill" : "star")
                    .font(.system(size: 10))
                if !store.favoriteSessions.isEmpty {
                    Text("\(store.favoriteSessions.count)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(store.showFavoritesOnly ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(store.showFavoritesOnly ? Color.yellow.opacity(0.15) : .clear)
            )
        }
        .buttonStyle(.plain)
        .help(store.showFavoritesOnly ? "Show all sessions" : "Show favorites only")
        .accessibilityLabel("Show favorites only")
        .accessibilityValue(store.showFavoritesOnly
                            ? "on, \(store.favoriteSessions.count) favorites"
                            : "off, \(store.favoriteSessions.count) favorites")
    }
}

/// The switch for showing only the sessions whose transcript is about to be deleted.
///
/// Claude Code removes a transcript `cleanupPeriodDays` (30 by default) after its last activity,
/// and with it everything but the prompts. This narrows the list to the sessions inside the last
/// week of that window, so one worth keeping can be resumed — which resets its clock — before it
/// goes. The rows say how many days are left.
///
/// Hidden when nothing is due, for the same reason as the running filter: a control that can only
/// empty the list is worse than no control, and there is no way to make a session expire on
/// demand. It stays while switched on, so the filter can always be switched off again.
private struct ExpiringFilterToggle: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        let count = store.expiringSessions.count
        if count > 0 || store.showExpiringOnly {
            Button {
                store.showExpiringOnly.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: store.showExpiringOnly ? "hourglass.bottomhalf.filled" : "hourglass")
                        .font(.system(size: 10))
                    Text("\(count)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                }
                .foregroundStyle(store.showExpiringOnly ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(store.showExpiringOnly ? Color.orange.opacity(0.15) : .clear)
                )
            }
            .buttonStyle(.plain)
            .help(store.showExpiringOnly
                  ? "Show all sessions"
                  : Self.hint(count: count))
            .accessibilityLabel("Show expiring sessions only")
            .accessibilityValue(store.showExpiringOnly ? "on, \(count) expiring" : "off, \(count) expiring")
        }
    }

    /// Says what "expiring" means, because the hourglass alone does not.
    static func hint(count: Int) -> String {
        let days = TranscriptRetention.warningDays
        return count == 1
            ? "Show the session whose transcript Claude Code will delete within \(days) days"
            : "Show the \(count) sessions whose transcripts Claude Code will delete within \(days) days"
    }
}

private struct ProjectFilterMenu: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        Menu {
            Button {
                store.projectFilter = nil
            } label: {
                Label("All projects", systemImage: store.projectFilter == nil ? "checkmark" : "")
            }
            if !store.projectOptions.isEmpty {
                Divider()
            }
            ForEach(store.projectOptions) { option in
                Button {
                    store.projectFilter = option.label
                } label: {
                    Label(
                        "\(option.label)  (\(option.count))",
                        systemImage: store.projectFilter == option.label ? "checkmark" : ""
                    )
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "folder")
                    .font(.system(size: 10))
                Text(store.projectFilter ?? "Project")
                    .font(.system(size: 11))
                    .lineLimit(1)
                    // Capped and middle-truncated so a long disambiguated label
                    // ("Yousician-App/YousicianCore") stops at a fixed width and keeps both the
                    // distinguishing parent and the repo name, instead of `fixedSize` forcing the
                    // button wide enough to overlap the favorites count next to it.
                    .truncationMode(.middle)
                    .frame(maxWidth: 120)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Filter by project")
        .accessibilityValue(store.projectFilter ?? "all projects")
    }
}

// MARK: - Bottom bar

private struct FooterBar: View {
    @Environment(SessionStore.self) private var store
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(statusText)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .accessibilityLabel(statusText.isEmpty ? "Loading" : statusText)

            // Only present when something is actually wrong, so the normal footer is unchanged.
            // It leads to Settings rather than explaining itself here: the consequence takes a
            // sentence or two, and there is no room for that on one line.
            if let warning = store.healthWarnings.first {
                Button(action: onOpenSettings) {
                    Label(warning.summary, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("\(warning.cause) Click for details.")
                .accessibilityLabel("Warning: \(warning.summary). \(warning.consequence)")
                .accessibilityHint("Opens Settings")
            }

            Spacer()

            Button {
                store.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help("Refresh")
            .accessibilityLabel("Refresh the session list")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help("Quit Chatbrain")
            .keyboardShortcut("q")
            .accessibilityLabel("Quit Chatbrain")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var statusText: String {
        guard store.state == .loaded else { return "" }
        let total = store.allSessions.count
        let shown = store.filteredSessions.count
        var text = shown == total
            ? "\(total) \(total == 1 ? "session" : "sessions")"
            : "\(shown) / \(total) sessions"

        let liveCount = store.liveSessions.count
        if liveCount > 0 {
            text += " · \(liveCount) live"
        }
        if store.isRefreshing {
            text += " · refreshing…"
        } else if store.stats.buildDuration > 0 {
            text += String(format: " · %.0f ms", store.stats.buildDuration * 1000)
            if store.stats.reusedFromCacheCount > 0 {
                text += " (\(store.stats.reusedFromCacheCount) cached)"
            }
        }
        return text
    }
}

// MARK: - Empty states

private struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            if let message {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
