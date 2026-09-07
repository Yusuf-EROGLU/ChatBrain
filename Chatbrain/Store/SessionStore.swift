import Foundation
import Observation

/// The state of the list.
enum SessionLoadState: Equatable {
    case idle
    /// No data yet, the first scan is running.
    case loading
    case loaded
    /// `~/.claude` is missing — Claude Code never ran, or it lives somewhere else.
    case claudeDirectoryMissing
    case failed(String)
}

/// Measurements from one scan — for the footer and diagnostics.
struct IndexStats {
    var sessionCount = 0
    var transcriptCount = 0
    var archiveCount = 0
    var liveCount = 0
    var reusedFromCacheCount = 0
    var parsedCount = 0
    var failedCount = 0
    var buildDuration: TimeInterval = 0
    var cacheWriteError: String?

    init() {}

    init(_ index: SessionIndex) {
        sessionCount = index.sessions.count
        transcriptCount = index.transcriptCount
        archiveCount = index.archiveCount
        liveCount = index.liveCount
        reusedFromCacheCount = index.reusedFromCacheCount
        parsedCount = index.parsedCount
        failedCount = index.failedTranscripts.count
        buildDuration = index.buildDuration
        cacheWriteError = index.cacheWriteError
    }
}

/// One project as it appears in the filter menu.
struct ProjectFilterOption: Identifiable, Hashable {
    var id: String { label }
    let label: String
    let count: Int
}

/// A distinct project folder in the list — for the Settings "Project folders" section.
struct ProjectLocation: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let label: String
    var count: Int
    /// How many sessions here were reassigned by the user.
    var movedCount: Int
    /// The derived folders those reassigned sessions came from.
    var originalPaths: [String]

    var isMoved: Bool { movedCount > 0 }
}

/// The single source feeding the list.
///
/// Launch happens in two stages: the cached rows are shown immediately, the full scan runs in
/// the background and refreshes the list when it finishes. If the cache cannot be opened the
/// app still works — every launch just does a full scan and search falls back to the in-memory
/// path.
@Observable
@MainActor
final class SessionStore {
    static let shared = SessionStore()

    private let paths: ClaudePaths
    private let cache: SessionCache?

    private(set) var allSessions: [SessionSummary] = []
    private(set) var state: SessionLoadState = .idle
    private(set) var stats = IndexStats()
    private(set) var lastLoadedAt: Date?
    /// The data on screen came from the cache; the full scan has not finished yet.
    private(set) var isRefreshing = false

    /// Where the first data shown came from.
    enum FirstPaintSource: String {
        /// Nothing has been shown yet.
        case none
        /// From the cache — the user sees a list without waiting.
        case cache
        /// From a full scan (the cache was empty or could not be opened).
        case scan
    }

    private(set) var firstPaintSource: FirstPaintSource = .none
    /// How long it took for the first data to be ready on screen.
    private(set) var firstPaintDuration: TimeInterval = 0

    private(set) var searchText = ""
    /// The identifiers search matched. `nil` means no search filter.
    private var searchMatchIds: Set<String>?

    var projectFilter: String?
    /// Show favorites only.
    var showFavoritesOnly = false
    /// Show only the sessions running right now.
    var showLiveOnly = false
    /// Show only the sessions whose transcript Claude Code is about to delete.
    var showExpiringOnly = false

    /// How long Claude Code keeps transcripts — read from `~/.claude/settings.json` once, at
    /// launch. A change to the setting takes effect the next time the app starts.
    let retention: TranscriptRetention
    /// The clock the expiry filter reads. Injectable so tests never depend on the wall clock.
    private let now: () -> Date

    /// The scan in flight. Prevents a second concurrent scan and lets tests await it.
    private var loadTask: Task<Void, Never>?
    /// A refresh request that arrived while a scan was running. It must not be lost: during an
    /// active session a file can change at any moment, and if that change lands mid-scan and
    /// gets dropped the list stays stale.
    private var needsAnotherLoad = false

    /// A short-lived message shown in place of a row's subtitle.
    enum RowNotice: Equatable {
        case resumeCommandCopied
        /// Renaming only affects Chatbrain — worth saying, because the obvious expectation is
        /// that it renames the session in Claude Code too.
        case renamedInChatbrainOnly
        /// A double click is handing the session to a terminal.
        case openingInTerminal(app: String)
        /// The session is running right now, so it was **not** opened again.
        case sessionAlreadyOpen(isBusy: Bool)
        case terminalLaunchFailed(reason: String)

        /// How long the row shows it.
        var duration: Duration {
            switch self {
            // Just acknowledging a click.
            case .resumeCommandCopied, .openingInTerminal: return .seconds(2)
            // Telling the user something, so it stays longer.
            case .renamedInChatbrainOnly: return .seconds(4)
            case .sessionAlreadyOpen: return .seconds(5)
            // A failure has to survive being glanced at.
            case .terminalLaunchFailed: return .seconds(6)
            }
        }
    }

    /// What a notice belongs to. Almost always a row — the "new chat" button has none.
    enum NoticeTarget: Equatable {
        case session(String)
        case newSession
    }

    /// The notice showing right now, and what it belongs to.
    ///
    /// Held in the store rather than in the row's `@State`: while a session is live the list
    /// refreshes about once a second, and `LazyVStack` recreates row views, which would drop the
    /// notice mid-flash.
    ///
    /// One slot rather than one per kind: notices are messages about the last thing the user did,
    /// and only one thing was last. The newest replaces whatever was there.
    private(set) var activeNotice: (target: NoticeTarget, notice: RowNotice)?
    private var noticeTask: Task<Void, Never>?

    private var watcher: FolderWatcher?
    /// How many times the file watcher fired — for diagnostics.
    private(set) var watcherFireCount = 0

    /// Where a copied command goes. Injectable so tests can assert the exact string without
    /// clobbering the user's real pasteboard.
    private let copyToClipboard: (String) -> Void
    /// Opens a session in a terminal. Injectable so tests exercise the real script writing
    /// without a terminal window appearing on screen.
    private let terminal: TerminalLauncher

    init(
        paths: ClaudePaths = .default,
        cache: SessionCache? = SessionCache.open(),
        copyToClipboard: @escaping (String) -> Void = Clipboard.copy,
        terminal: TerminalLauncher = .shared,
        retention: TranscriptRetention? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.paths = paths
        self.cache = cache
        self.copyToClipboard = copyToClipboard
        self.terminal = terminal
        self.retention = retention ?? TranscriptRetention.load(paths: paths)
        self.now = now
    }

    var lastLoadDuration: TimeInterval { stats.buildDuration }

    // MARK: - Health

    /// Something went wrong that the user cannot see from the list itself.
    ///
    /// These conditions were being collected and thrown away: the app kept working, quietly worse.
    /// A cache that cannot be opened silently drops search from "every prompt in every session" to
    /// the title and the first and last prompt, which looks like search simply not finding things.
    /// Reporting a degraded state is the whole point — a silent downgrade is worse than an error.
    enum HealthWarning: Equatable {
        /// No cache at all: search is in-memory only and every launch does a full scan.
        case cacheUnavailable
        /// The cache opened but the scan could not be written to it.
        case cacheWriteFailed(String)
        /// Transcripts that exist but could not be read.
        case unreadableTranscripts(Int)

        /// One line for the footer.
        var summary: String {
            switch self {
            case .cacheUnavailable: return "Search is limited"
            case .cacheWriteFailed: return "Cache not writable"
            case .unreadableTranscripts(let count):
                return count == 1 ? "1 unreadable transcript" : "\(count) unreadable transcripts"
            }
        }

        /// What happened.
        var cause: String {
            switch self {
            case .cacheUnavailable:
                return "The cache database could not be opened."
            case .cacheWriteFailed(let reason):
                return "The scan could not be written to the cache: \(reason)"
            case .unreadableTranscripts(let count):
                return "\(count) transcript file(s) under ~/.claude could not be read."
            }
        }

        /// What it means for the user — the part that is actually actionable.
        var consequence: String {
            switch self {
            case .cacheUnavailable:
                return "Search covers titles, project names, branches and the first and last prompt "
                    + "only, not every prompt in a session. Every launch also does a full scan "
                    + "instead of showing cached rows immediately."
            case .cacheWriteFailed:
                return "The list is correct, but nothing was saved, so the next launch has to scan "
                    + "everything again and search may miss recent sessions."
            case .unreadableTranscripts:
                return "Those sessions are still listed from the prompt history, but without "
                    + "replies, durations or a full prompt list."
            }
        }
    }

    /// Is the cache available? When it is not, search falls back to the in-memory path.
    var isCacheAvailable: Bool { cache != nil }

    /// The conditions worth telling the user about, most serious first.
    var healthWarnings: [HealthWarning] {
        Self.healthWarnings(cacheAvailable: isCacheAvailable, stats: stats)
    }

    /// Kept as a pure `nonisolated` function so the mapping can be tested without a store, a cache,
    /// a scan or the main actor.
    nonisolated static func healthWarnings(cacheAvailable: Bool, stats: IndexStats) -> [HealthWarning] {
        var warnings: [HealthWarning] = []
        if !cacheAvailable {
            warnings.append(.cacheUnavailable)
        } else if let error = stats.cacheWriteError {
            // Only one cache warning at a time: with no cache there is nothing to fail to write.
            warnings.append(.cacheWriteFailed(error))
        }
        if stats.failedCount > 0 {
            warnings.append(.unreadableTranscripts(stats.failedCount))
        }
        return warnings
    }

    // MARK: - Loading

    /// Loads if nothing has been loaded yet, and starts the file watcher.
    /// The state check keeps the panel from rescanning every time it opens.
    func loadIfNeeded() {
        startWatching()
        guard state == .idle else { return }
        reload()
    }

    func reload() {
        // A live session writes to ~/.claude continuously, so the watcher fires a rescan about
        // once a second. Rebuilding the list under an open inline editor tears its text field
        // down and its focus-loss handler commits the half-finished draft — so the rename appears
        // to do nothing. Hold refreshes until the edit ends, then run one.
        guard !isInlineEditing || state != .loaded else {
            deferredRefreshWhileEditing = true
            return
        }

        guard loadTask == nil else {
            needsAnotherLoad = true
            return
        }

        // Show the cached rows straight away: measured 8.5 ms for 161 rows, whereas a
        // full scan has to parse the transcripts.
        if state == .idle {
            let clock = DispatchTime.now()
            let cached = cache?.loadSummaries() ?? []
            if !cached.isEmpty {
                let live = LiveSessions.load(paths: paths)
                allSessions = cached.map { session in
                    var updated = session
                    updated.live = live[session.id]
                    return updated
                }
                applyProjectOverridesAndStamp(&allSessions)
                state = .loaded
                isRefreshing = true
                firstPaintSource = .cache
                firstPaintDuration = Self.elapsed(since: clock)
            } else {
                state = .loading
            }
        } else {
            isRefreshing = true
        }

        let paths = self.paths
        let cache = self.cache
        loadTask = Task {
            let index = await Task.detached(priority: .userInitiated) {
                SessionIndexBuilder.build(paths: paths, cache: cache)
            }.value
            self.apply(index, claudeExists: paths.rootExists)
            self.loadTask = nil

            if self.needsAnotherLoad {
                self.needsAnotherLoad = false
                self.reload()
            }
        }
    }

    // MARK: - Live refresh

    /// Starts watching for changes under `~/.claude`.
    ///
    /// The watcher throttles: the first change is reflected immediately, after which the list
    /// refreshes at most once every 1.5 seconds. The refresh is already incremental — unchanged
    /// transcripts come from the cache, and a warm scan measures at 82 ms against 1313 ms cold.
    func startWatching() {
        guard watcher == nil, paths.rootExists else { return }

        let watcher = FolderWatcher(root: paths.root) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watcherFireCount += 1
                self.reload()
            }
        }
        watcher.start()
        self.watcher = watcher
    }

    func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    private func apply(_ index: SessionIndex, claudeExists: Bool) {
        allSessions = index.sessions
        applyProjectOverridesAndStamp(&allSessions)
        stats = IndexStats(index)
        lastLoadedAt = Date()
        isRefreshing = false
        state = claudeExists ? .loaded : .claudeDirectoryMissing

        if firstPaintSource == .none {
            firstPaintSource = .scan
            firstPaintDuration = index.buildDuration
        }
        // The identifiers may have changed; recompute the search result.
        computeSearchMatches()
    }

    private static func elapsed(since clock: DispatchTime) -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000_000
    }

    // MARK: - Search and filters

    func setSearchText(_ text: String) {
        guard text != searchText else { return }
        searchText = text
        computeSearchMatches()
    }

    /// Runs the search.
    ///
    /// With a cache it goes to the FTS5 table: **every** prompt in the session plus Claude's
    /// reply texts are covered. Without a cache it falls back to matching in memory against
    /// `SessionSummary.searchBlob`, which only sees the title, project, branch and the first
    /// and last prompt.
    private func computeSearchMatches() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        // A query with no letters or digits (e.g. "...") is not treated as a filter; the list
        // is left alone rather than emptied.
        guard !query.isEmpty, FTSQuery.expression(for: query) != nil else {
            searchMatchIds = nil
            return
        }

        if let ids = cache?.search(query) {
            // A rename does not rewrite the FTS row for that session (the document is only
            // regenerated when the transcript changes), so a freshly renamed session would be
            // unfindable by its new name. Union in the in-memory name matches to close that gap.
            searchMatchIds = ids.union(customNameMatches(folded: SearchFold.fold(query)))
            return
        }

        let needle = SearchFold.fold(query)
        searchMatchIds = Set(allSessions.lazy.filter { $0.searchBlob.contains(needle) }.map(\.id))
    }

    /// The list with the search and project filters applied.
    var filteredSessions: [SessionSummary] {
        var result = allSessions

        if showFavoritesOnly {
            result = result.filter(\.isFavorite)
        }
        if showLiveOnly {
            result = result.filter(\.isLive)
        }
        if showExpiringOnly {
            let expiring = Set(expiringSessions.map(\.id))
            result = result.filter { expiring.contains($0.id) }
        }
        if let projectFilter {
            result = result.filter { $0.displayProjectLabel == projectFilter }
        }
        if let searchMatchIds {
            result = result.filter { searchMatchIds.contains($0.id) }
        }
        return result
    }

    var groupedSessions: [SessionGroup] {
        SessionGrouper().group(filteredSessions)
    }

    // MARK: - Keyboard selection

    /// The row the keyboard is on, by identifier.
    ///
    /// Held by id rather than by index because the list is rebuilt about once a second while a
    /// session is live, and an index would silently point at a different row after every scan.
    private(set) var selectedSessionId: String?

    var selectedSession: SessionSummary? {
        guard let selectedSessionId else { return nil }
        return filteredSessions.first { $0.id == selectedSessionId }
    }

    /// Moves the selection by `offset` through the list as it is currently filtered.
    ///
    /// With nothing selected, the first press selects an end rather than jumping into the middle:
    /// down starts at the top, up starts at the bottom. Selection clamps instead of wrapping —
    /// wrapping in a list this long loses the user's place.
    func moveSelection(by offset: Int) {
        let sessions = filteredSessions
        guard !sessions.isEmpty else {
            selectedSessionId = nil
            return
        }

        guard let current = selectedSessionId,
              let index = sessions.firstIndex(where: { $0.id == current })
        else {
            selectedSessionId = offset >= 0 ? sessions.first?.id : sessions.last?.id
            return
        }

        let next = min(max(index + offset, 0), sessions.count - 1)
        selectedSessionId = sessions[next].id
    }

    func select(_ sessionId: String?) {
        selectedSessionId = sessionId
    }

    /// Drops a selection that the current filter no longer contains, so the keyboard never acts on
    /// a row that is not on screen.
    func clearSelectionIfHidden() {
        guard let selectedSessionId else { return }
        if !filteredSessions.contains(where: { $0.id == selectedSessionId }) {
            self.selectedSessionId = nil
        }
    }

    /// Projects for the filter menu — the one with the most sessions first.
    var projectOptions: [ProjectFilterOption] {
        Dictionary(grouping: allSessions, by: \.displayProjectLabel)
            .map { ProjectFilterOption(label: $0.key, count: $0.value.count) }
            .sorted { lhs, rhs in
                lhs.count != rhs.count ? lhs.count > rhs.count : lhs.label < rhs.label
            }
    }

    var liveSessions: [SessionSummary] {
        allSessions.filter(\.isLive)
    }

    /// The sessions whose transcript Claude Code will delete within
    /// `TranscriptRetention.warningDays` — the ones to resume now if they are worth keeping.
    var expiringSessions: [SessionSummary] {
        let now = now()
        return allSessions.filter { retention.expiry(of: $0, now: now)?.isSoon == true }
    }

    /// When this session's transcript goes, for the row. `nil` when there is nothing to delete.
    func expiry(of session: SessionSummary) -> TranscriptExpiry? {
        retention.expiry(of: session, now: now())
    }

    var hasActiveFilter: Bool {
        projectFilter != nil || searchMatchIds != nil || showFavoritesOnly || showLiveOnly
            || showExpiringOnly
    }

    func clearFilters() {
        setSearchText("")
        projectFilter = nil
        showFavoritesOnly = false
        showLiveOnly = false
        showExpiringOnly = false
    }

    /// Is there anything for Escape to clear? Used so Escape only acts when it would do something.
    var canClearFilters: Bool { hasActiveFilter || selectedSessionId != nil }

    /// What Escape does, in one place so the order is explicit: give up the keyboard selection
    /// first, and only clear the filters once nothing is selected. Two presses, two effects —
    /// clearing both at once makes it impossible to keep a filter and drop the selection.
    func escape() {
        if selectedSessionId != nil {
            selectedSessionId = nil
        } else {
            clearFilters()
        }
    }

    var favoriteSessions: [SessionSummary] {
        allSessions.filter(\.isFavorite)
    }

    // MARK: - Row clicks

    /// Routes a click on a row: one click copies, two open a terminal.
    ///
    /// The decision lives in `RowClickRouter`; the view only reports how many clicks the event
    /// carried.
    func rowClicked(_ sessionId: String, clickCount: Int?) {
        switch RowClickRouter.action(clickCount: clickCount) {
        case .copyResumeCommand:
            copyResumeCommand(for: sessionId)
        case .openInTerminal:
            openInTerminal(for: sessionId)
        case .ignore:
            break
        }
    }

    // MARK: - Resume command

    /// Copies the session's resume command to the clipboard.
    ///
    /// This is what a single click on a row does. No transcript parsing is needed — the command
    /// is derived from the session id and project path, both already in memory.
    func copyResumeCommand(for sessionId: String) {
        guard let session = allSessions.first(where: { $0.id == sessionId }) else { return }
        copyToClipboard(session.resumeCommand)
        show(.resumeCommandCopied, for: sessionId)
    }

    func didJustCopy(_ sessionId: String) -> Bool {
        recentlyCopiedSessionId == sessionId
    }

    /// The row whose resume command was just copied, if any.
    var recentlyCopiedSessionId: String? {
        sessionId(showing: .resumeCommandCopied)
    }

    // MARK: - Opening in a terminal

    /// Opens the session in a terminal window with its resume command already running.
    ///
    /// This is what a double click on a row does. Returns whether the terminal was handed the
    /// script — the panel closes as soon as the terminal takes focus, so on success the notice is
    /// barely seen; on failure nothing else takes focus and the row keeps explaining itself.
    ///
    /// A **live** session is refused unless `force` is set. It is already running in a terminal
    /// somewhere, and resuming it a second time leaves two Claude Code processes appending to one
    /// transcript. The row says so instead, and the `⋯` menu offers the deliberate way through —
    /// where the item is labelled "open a second window", so nobody gets there by accident.
    @discardableResult
    func openInTerminal(for sessionId: String, force: Bool = false) -> Bool {
        guard let session = allSessions.first(where: { $0.id == sessionId }) else { return false }

        if let live = session.live, !force {
            show(.sessionAlreadyOpen(isBusy: live.isBusy), for: sessionId)
            return false
        }

        return launch(.session(sessionId)) { try terminal.launch(session) }
    }

    // MARK: - Starting a new session

    /// Where the "new chat" button would start a session.
    ///
    /// `nil` when no project is selected — without a folder there is nothing to start a session
    /// in, and picking one for the user would be a guess.
    struct NewSessionTarget: Equatable {
        let projectLabel: String
        /// Folders carrying this label that exist right now, most recently used first.
        ///
        /// Normally one. `projectLabel` is the last path component, so two projects in different
        /// parents can share it (`~/a/Core` and `~/b/Core`) — in that case the user picks.
        let directories: [String]
        /// A folder is recorded for this project but is no longer on disk.
        let hasMissingDirectory: Bool

        var isAvailable: Bool { !directories.isEmpty }
    }

    var newSessionTarget: NewSessionTarget? {
        guard let projectFilter else { return nil }

        // Newest session first, so the folder the user worked in most recently comes first.
        let matching = allSessions
            .filter { $0.displayProjectLabel == projectFilter }
            .sorted { $0.sortDate > $1.sortDate }

        var seen: Set<String> = []
        var existing: [String] = []
        var missing = false
        for path in matching.compactMap(\.projectPath) where seen.insert(path).inserted {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                existing.append(path)
            } else {
                missing = true
            }
        }

        return NewSessionTarget(
            projectLabel: projectFilter,
            directories: existing,
            hasMissingDirectory: missing
        )
    }

    /// Opens a terminal in the folder and starts a new Claude Code session there.
    @discardableResult
    func startNewSession(in directory: String) -> Bool {
        launch(.newSession) { try terminal.launchNewSession(in: directory) }
    }

    /// Runs a launch and turns its outcome into a notice. Shared so a failure reads the same
    /// wherever it came from.
    private func launch(_ target: NoticeTarget, _ work: () throws -> Void) -> Bool {
        do {
            try work()
            show(.openingInTerminal(app: terminal.appName), for: target)
            return true
        } catch let failure as TerminalLauncher.Failure {
            show(.terminalLaunchFailed(reason: failure.message), for: target)
            return false
        } catch {
            show(.terminalLaunchFailed(reason: error.localizedDescription), for: target)
            return false
        }
    }

    // MARK: - Notices

    /// The notice a row should show right now, if any.
    func notice(for sessionId: String) -> RowNotice? {
        notice(for: .session(sessionId))
    }

    func notice(for target: NoticeTarget) -> RowNotice? {
        guard let activeNotice, activeNotice.target == target else { return nil }
        return activeNotice.notice
    }

    private func show(_ notice: RowNotice, for sessionId: String) {
        show(notice, for: .session(sessionId))
    }

    /// Shows a notice and schedules its removal.
    private func show(_ notice: RowNotice, for target: NoticeTarget) {
        activeNotice = (target, notice)
        noticeTask?.cancel()
        noticeTask = Task { [target, notice] in
            try? await Task.sleep(for: notice.duration)
            guard !Task.isCancelled else { return }
            // Only clear what this task put there: by now the user may have triggered another
            // notice, and its own timer owns it.
            if self.activeNotice?.target == target, self.activeNotice?.notice == notice {
                self.activeNotice = nil
            }
        }
    }

    private func clearNotice() {
        noticeTask?.cancel()
        activeNotice = nil
    }

    private func sessionId(showing notice: RowNotice) -> String? {
        guard let activeNotice, activeNotice.notice == notice,
              case .session(let id) = activeNotice.target
        else { return nil }
        return id
    }

    // MARK: - Renaming

    /// The session being renamed right now, if any.
    ///
    /// Lives here for the same reason as the copy confirmation: the list refreshes about once a
    /// second while a session is live, and `LazyVStack` recreates row views. Row-local `@State`
    /// would drop the text field mid-edit. It also lets the list row and the detail header share
    /// one editing session.
    private(set) var renamingSessionId: String?
    /// The text field's working value while editing.
    var renameDraft = ""

    /// The session whose project folder is being edited inline, if any. Parallel to renaming
    /// rather than a shared mode, so it never interferes with a rename in progress.
    private(set) var editingProjectSessionId: String?
    /// The path field's working value while editing.
    var projectDraft = ""

    /// A live-refresh arrived while an inline editor was open and was held back; it runs once the
    /// edit ends.
    private var deferredRefreshWhileEditing = false

    /// Is an inline text editor (rename or project folder) open right now? While it is, the list
    /// must not be rebuilt under it, and Return must reach the field rather than the row shortcuts.
    var isInlineEditing: Bool { renamingSessionId != nil || editingProjectSessionId != nil }

    func beginRename(_ sessionId: String) {
        guard let session = allSessions.first(where: { $0.id == sessionId }) else { return }
        renamingSessionId = sessionId
        // Seed with what is on screen, so renaming an already-renamed session starts from the
        // current name rather than from the derived title.
        renameDraft = session.displayTitle
    }

    func cancelRename() {
        renamingSessionId = nil
        renameDraft = ""
        flushDeferredRefresh()
    }

    /// Commits the draft. An empty name clears the override and restores the derived title.
    func commitRename() {
        guard let sessionId = renamingSessionId else { return }
        let hadName = allSessions.first { $0.id == sessionId }?.isRenamed ?? false
        setCustomName(renameDraft, for: sessionId)
        cancelRename()

        // Only worth saying when a name was actually set. Clearing one needs no warning.
        let hasName = allSessions.first { $0.id == sessionId }?.isRenamed ?? false
        if hasName {
            show(.renamedInChatbrainOnly, for: sessionId)
        } else if hadName {
            clearNotice()
        }
    }

    /// The row showing the "Chatbrain only" notice, if any.
    var recentlyRenamedSessionId: String? {
        sessionId(showing: .renamedInChatbrainOnly)
    }

    /// Clears the user-typed name and restores the derived title.
    func resetName(for sessionId: String) {
        setCustomName(nil, for: sessionId)
    }

    private func setCustomName(_ name: String?, for sessionId: String) {
        guard let index = allSessions.firstIndex(where: { $0.id == sessionId }) else { return }

        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        // Nothing to do if the name is unchanged — avoids a pointless write and a pointless
        // search recompute.
        guard trimmed != allSessions[index].customName else { return }

        allSessions[index].applyCustomName(trimmed)
        try? cache?.setCustomName(trimmed, for: sessionId)
        // The name is part of what search matches, so the current query has to be re-evaluated.
        computeSearchMatches()
    }

    func isRenaming(_ sessionId: String) -> Bool {
        renamingSessionId == sessionId
    }

    // MARK: - Project folder reassignment

    /// Applies the stored folder reassignments to a freshly built list, then disambiguates the
    /// labels. Overrides are applied here, at display time, rather than being baked into the cache
    /// so the derived folder stays recoverable and a reset needs nothing but clearing the row.
    private func applyProjectOverridesAndStamp(_ sessions: inout [SessionSummary]) {
        let overrides = cache?.projectOverrides() ?? [:]
        if !overrides.isEmpty {
            for index in sessions.indices {
                if let path = overrides[sessions[index].id] {
                    sessions[index].applyProjectOverride(path)
                }
            }
        }
        ProjectDisambiguator.stamp(&sessions)
    }

    /// The distinct project folders in the list, most sessions first — for Settings.
    var projectLocations: [ProjectLocation] {
        var byPath: [String: ProjectLocation] = [:]
        var order: [String] = []
        for session in allSessions {
            guard let path = session.projectPath?.nilIfEmpty else { continue }
            if var existing = byPath[path] {
                existing.count += 1
                if session.isProjectMoved {
                    existing.movedCount += 1
                    if let original = session.originalProjectPath, !existing.originalPaths.contains(original) {
                        existing.originalPaths.append(original)
                    }
                }
                byPath[path] = existing
            } else {
                order.append(path)
                byPath[path] = ProjectLocation(
                    path: path,
                    label: session.displayProjectLabel,
                    count: 1,
                    movedCount: session.isProjectMoved ? 1 : 0,
                    originalPaths: session.isProjectMoved ? [session.originalProjectPath].compactMap { $0 } : []
                )
            }
        }
        return order.compactMap { byPath[$0] }.sorted { $0.count > $1.count }
    }

    /// Reassigns one session's project folder. An empty path clears the reassignment.
    ///
    /// Applied in memory and persisted, without a rescan — nothing on disk changed. The derived
    /// folder is preserved in `originalProjectPath`, so a reset restores it with no reparse.
    func setProjectFolder(_ path: String?, for sessionId: String) {
        guard let index = allSessions.firstIndex(where: { $0.id == sessionId }) else { return }
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        allSessions[index].applyProjectOverride(trimmed)
        try? cache?.setProjectOverride(trimmed, for: sessionId)
        restampAndRecompute()
    }

    func resetProjectFolder(for sessionId: String) {
        setProjectFolder(nil, for: sessionId)
    }

    /// Moves every session currently under `oldPath` to `newPath` — the bulk case after a repo
    /// move. Returns how many were moved. A no-op when the paths match or `newPath` is empty.
    @discardableResult
    func moveProject(from oldPath: String, to newPath: String) -> Int {
        let target = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, target != oldPath else { return 0 }
        var moved = 0
        for index in allSessions.indices where allSessions[index].projectPath == oldPath {
            allSessions[index].applyProjectOverride(target)
            try? cache?.setProjectOverride(target, for: allSessions[index].id)
            moved += 1
        }
        if moved > 0 { restampAndRecompute() }
        return moved
    }

    /// Clears the reassignment for every moved session currently under `path`, restoring the
    /// derived folder. Returns how many were reset.
    @discardableResult
    func resetProject(at path: String) -> Int {
        var reset = 0
        for index in allSessions.indices where allSessions[index].projectPath == path && allSessions[index].isProjectMoved {
            allSessions[index].applyProjectOverride(nil)
            try? cache?.setProjectOverride(nil, for: allSessions[index].id)
            reset += 1
        }
        if reset > 0 { restampAndRecompute() }
        return reset
    }

    private func restampAndRecompute() {
        ProjectDisambiguator.stamp(&allSessions)
        // The selected project filter may now name a group that no longer exists.
        if let filter = projectFilter, !allSessions.contains(where: { $0.displayProjectLabel == filter }) {
            projectFilter = nil
        }
        computeSearchMatches()
    }

    // MARK: - Inline project-folder editing

    func beginEditProjectFolder(_ sessionId: String) {
        guard let session = allSessions.first(where: { $0.id == sessionId }) else { return }
        // Cancel a rename first: the two inline editors must never both be open on one row.
        cancelRename()
        editingProjectSessionId = sessionId
        projectDraft = session.projectPath ?? ""
    }

    func cancelEditProjectFolder() {
        editingProjectSessionId = nil
        projectDraft = ""
        flushDeferredRefresh()
    }

    /// Runs the refresh that was held back during an edit, if any.
    private func flushDeferredRefresh() {
        guard deferredRefreshWhileEditing, !isInlineEditing else { return }
        deferredRefreshWhileEditing = false
        reload()
    }

    func commitEditProjectFolder() {
        guard let sessionId = editingProjectSessionId else { return }
        setProjectFolder(projectDraft, for: sessionId)
        cancelEditProjectFolder()
    }

    func isEditingProjectFolder(_ sessionId: String) -> Bool {
        editingProjectSessionId == sessionId
    }

    var renamedSessions: [SessionSummary] {
        allSessions.filter(\.isRenamed)
    }

    // MARK: - Favorites

    /// Toggles the favorite state.
    ///
    /// The in-memory list updates immediately so the UI doesn't wait; persistence lives in the
    /// separate `favorites` table. The next scan reads the flag back from there, so scan order
    /// does not matter.
    func toggleFavorite(_ sessionId: String) {
        guard let index = allSessions.firstIndex(where: { $0.id == sessionId }) else { return }
        let newValue = !allSessions[index].isFavorite
        allSessions[index].isFavorite = newValue
        try? cache?.setFavorite(sessionId, isFavorite: newValue)
    }

    func isFavorite(_ sessionId: String) -> Bool {
        allSessions.first { $0.id == sessionId }?.isFavorite ?? false
    }

    /// Sessions whose user-typed name matches the folded query.
    private func customNameMatches(folded needle: String) -> Set<String> {
        guard !needle.isEmpty else { return [] }
        return Set(
            allSessions.lazy
                .filter { session in
                    guard let name = session.customName else { return false }
                    return SearchFold.fold(name).contains(needle)
                }
                .map(\.id)
        )
    }

    // MARK: - Hooks

    /// Waits for the scan in flight to finish.
    ///
    /// Deliberately **not** behind `#if DEBUG`: the `--watchtest` diagnostic awaits a scan too,
    /// and the diagnostic modes ship in every configuration. Guarding it broke the Release build.
    func waitForLoadForTesting() async {
        await loadTask?.value
    }

    #if DEBUG
    /// For exercising the filter and grouping logic without touching disk.
    func setSessionsForTesting(_ sessions: [SessionSummary]) {
        allSessions = sessions
        applyProjectOverridesAndStamp(&allSessions)
        state = .loaded
        computeSearchMatches()
    }

    /// Waits for the row notice showing right now to time out.
    func waitForNoticeForTesting() async {
        await noticeTask?.value
    }

    /// The terminal launcher the store was built with — so a test can read back the script it
    /// wrote without reaching into the store's internals.
    var terminalForTesting: TerminalLauncher { terminal }
    #endif
}
