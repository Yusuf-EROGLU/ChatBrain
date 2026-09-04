import AppKit
import SwiftUI

/// One row in the list.
///
/// Clicking the row **copies the resume command**, double-clicking **opens the session in a
/// terminal** — the two things you actually want from a past session. Everything else (details,
/// project folder, transcript) lives behind the `⋯` menu.
///
/// The star and the menu are **siblings of** the row button, not children of it. With nested
/// `Button`s on macOS it is not reliable which one receives the click, and pressing the star
/// must not copy anything. The hover highlight covers all three, which is why the state lives
/// here.
struct SessionListItem: View {
    let session: SessionSummary
    let timeLabel: SessionTimeLabel
    /// Decides whether the row warns that its transcript is about to be deleted.
    let retention: TranscriptRetention
    /// A click on the row. The click count comes from the event that triggered it, so the
    /// receiver can tell a single click from a double one.
    let onRowClick: (Int?) -> Void
    let onCopyResumeCommand: () -> Void
    let onOpenInTerminal: () -> Void
    let onOpenDetail: () -> Void
    let onToggleFavorite: () -> Void
    let onBeginRename: () -> Void
    let onResetName: () -> Void
    let onChangeProjectFolder: () -> Void
    let onResetProjectFolder: () -> Void
    /// A short-lived notice to show in place of the subtitle, if any.
    let notice: SessionStore.RowNotice?
    /// This row is being renamed; it shows a text field instead of the title.
    let isRenaming: Bool
    /// This row's project folder is being edited; it shows a path field instead of the title.
    let isEditingProjectFolder: Bool
    /// The keyboard is on this row.
    let isSelected: Bool

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 0) {
            if isRenaming {
                // No enclosing button while editing: a `TextField` inside a `Button` label never
                // receives keystrokes.
                RenameField(session: session, timeLabel: timeLabel)
            } else if isEditingProjectFolder {
                RowProjectField(session: session, timeLabel: timeLabel)
            } else {
                Button {
                    // Read inside the action, where the click being dispatched is still current.
                    onRowClick(RowClickRouter.currentClickCount())
                } label: {
                    SessionRow(session: session, timeLabel: timeLabel, retention: retention, notice: notice)
                }
                .buttonStyle(.plain)
                // The row's own text is assembled from several views, so it would otherwise be
                // read piece by piece. `accessibilityLabel` omits the click hints the tooltip
                // carries — useful once, noise on every row.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SessionRowPresentation.accessibilityLabel(
                    for: session,
                    expiry: retention.expiry(of: session, now: timeLabel.now)
                ))
                .accessibilityHint("Copies the resume command. Double-tap twice to open a terminal.")

                FavoriteStar(
                    isFavorite: session.isFavorite,
                    isRowHovered: isHovering,
                    action: onToggleFavorite
                )

                RowActionsMenu(
                    session: session,
                    isRowHovered: isHovering,
                    onOpenDetail: onOpenDetail,
                    onCopyResumeCommand: onCopyResumeCommand,
                    onOpenInTerminal: onOpenInTerminal,
                    onToggleFavorite: onToggleFavorite,
                    onBeginRename: onBeginRename,
                    onResetName: onResetName,
                    onChangeProjectFolder: onChangeProjectFolder,
                    onResetProjectFolder: onResetProjectFolder
                )
            }
        }
        .padding(.trailing, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.18)
                      : (isHovering ? Color.primary.opacity(0.07) : .clear))
        )
        // The keyboard selection needs a mark the mouse hover cannot be confused with, otherwise
        // there is no way to tell where Return would land.
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor.opacity(isSelected ? 0.55 : 0), lineWidth: 1)
        )
        .onHover { isHovering = $0 }
    }
}

/// The favorite button.
///
/// On favorited sessions the star is always visible — glancing at the list should tell you
/// which ones are marked. On the rest it only appears on hover, otherwise an empty star on every
/// row would just be noise.
struct FavoriteStar: View {
    let isFavorite: Bool
    let isRowHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: 11))
                .foregroundStyle(isFavorite ? AnyShapeStyle(.yellow) : AnyShapeStyle(.tertiary))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isFavorite || isRowHovered ? 1 : 0)
        .help(isFavorite ? "Remove from favorites" : "Add to favorites")
        .accessibilityLabel("Favorite")
        .accessibilityValue(isFavorite ? "on" : "off")
    }
}

/// The `⋯` menu holding everything the row click does not do.
///
/// Grouping the secondary actions here keeps the primary click unambiguous, and it puts
/// "open the project folder" and "reveal the transcript" one click away instead of two — they
/// used to be reachable only from inside the detail view.
struct RowActionsMenu: View {
    let session: SessionSummary
    let isRowHovered: Bool
    let onOpenDetail: () -> Void
    let onCopyResumeCommand: () -> Void
    let onOpenInTerminal: () -> Void
    let onToggleFavorite: () -> Void
    let onBeginRename: () -> Void
    let onResetName: () -> Void
    let onChangeProjectFolder: () -> Void
    let onResetProjectFolder: () -> Void

    var body: some View {
        Menu {
            Button("Open details", systemImage: "text.alignleft", action: onOpenDetail)
            Button("Rename…", systemImage: "pencil", action: onBeginRename)
            if session.isRenamed {
                Button("Reset name", systemImage: "arrow.uturn.backward", action: onResetName)
            }
            // Reassign the project folder — for a session whose repo was moved. The label says
            // "folder" rather than "path" because that is what the user chose in Finder.
            if session.projectPath != nil {
                Button("Change project folder…", systemImage: "folder.badge.gearshape", action: onChangeProjectFolder)
                if session.isProjectMoved {
                    Button("Reset project folder", systemImage: "arrow.uturn.backward", action: onResetProjectFolder)
                }
            }

            Divider()

            // Both of these are listed even though clicking the row does the same thing: the
            // menu is where a user looks to find out what is available, and a double click is
            // not something you discover on your own.
            Button("Copy resume command", systemImage: "doc.on.doc", action: onCopyResumeCommand)
            // For a live session the label carries the warning: the item states that a *second*
            // window is what you get, which is the only reason anyone would hesitate.
            Button(session.isLive
                   ? "Open a second window in \(TerminalLauncher.shared.appName)"
                   : "Open in \(TerminalLauncher.shared.appName)",
                   systemImage: "terminal",
                   action: onOpenInTerminal)

            if let path = session.projectPath, FileManager.default.fileExists(atPath: path) {
                Button("Open project folder", systemImage: "folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                }
            }
            if let url = session.transcriptURL, FileManager.default.fileExists(atPath: url.path) {
                Button("Reveal transcript in Finder", systemImage: "doc.text.magnifyingglass") {
                    NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
                }
            }

            Divider()

            Button(
                session.isFavorite ? "Remove from favorites" : "Add to favorites",
                systemImage: session.isFavorite ? "star.slash" : "star",
                action: onToggleFavorite
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(isRowHovered ? 1 : 0)
        .help("More actions")
        .accessibilityLabel("More actions for \(session.displayTitle)")
    }
}

/// Inline rename, in place of the row's title.
///
/// Editing happens in the row rather than in a sheet: a `MenuBarExtra` panel closes when it
/// loses focus, and a sheet fights that. Enter commits, Escape cancels, and clicking away
/// commits — the same contract as renaming a file in Finder.
private struct RenameField: View {
    let session: SessionSummary
    let timeLabel: SessionTimeLabel

    @Environment(SessionStore.self) private var store
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SessionStatusDot(kind: SessionRowPresentation.statusKind(for: session))
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 2) {
                TextField(
                    "Session name",
                    text: Binding(get: { store.renameDraft }, set: { store.renameDraft = $0 })
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .focused($isFocused)
                .onSubmit { store.commitRename() }
                .onExitCommand { store.cancelRename() }
                .onAppear { isFocused = true }
                // Losing focus means the user clicked elsewhere; committing is less surprising
                // than silently throwing the edit away.
                .onChange(of: isFocused) { _, focused in
                    if !focused { store.commitRename() }
                }

                Text("Enter to save · Esc to cancel · empty restores the original name")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Text(timeLabel.text(for: session))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .padding(.top, 1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
    }
}

/// The contents of a row. Hover highlight, favorite star and actions menu live in
/// `SessionListItem`.
struct SessionRow: View {
    let session: SessionSummary
    let presentation: SessionRowPresentation
    let notice: SessionStore.RowNotice?

    init(
        session: SessionSummary,
        timeLabel: SessionTimeLabel,
        retention: TranscriptRetention = .standard,
        notice: SessionStore.RowNotice? = nil
    ) {
        self.session = session
        self.notice = notice
        presentation = SessionRowPresentation(session: session, timeLabel: timeLabel, retention: retention)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SessionStatusDot(kind: presentation.statusKind)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(session.isArchive ? .secondary : .primary)

                // A notice replaces the subtitle instead of being added next to it, so the row
                // height never changes and the list does not jump.
                switch notice {
                case .resumeCommandCopied:
                    Label("Resume command copied", systemImage: "checkmark")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                case .renamedInChatbrainOnly:
                    Label("Renamed in Chatbrain only — Claude Code keeps its own name",
                          systemImage: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                case .openingInTerminal(let app):
                    Label("Opening in \(app)…", systemImage: "terminal")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                case .sessionAlreadyOpen(let isBusy):
                    // Says where to go rather than only what did not happen.
                    Label(isBusy
                          ? "Already open and working — ⋯ to open a second window"
                          : "Already open — ⋯ to open a second window",
                          systemImage: "exclamationmark.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                case .terminalLaunchFailed(let reason):
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                case nil:
                    Text(presentation.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if session.isRenamed {
                // So a renamed row is distinguishable from one whose title Claude Code derived.
                Image(systemName: "pencil")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 3)
            }
            if session.isProjectMoved {
                // Marks a row whose project folder was reassigned in Chatbrain.
                Image(systemName: "folder")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 3)
                    .help("Project folder changed in Chatbrain")
            }

            Text(presentation.timeLabel)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .padding(.top, 1)
        }
        .padding(.leading, 10)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .help(presentation.tooltip)
    }
}

/// The status marker on the leading edge of a row.
///
/// - filled green: a session running right now (it pulses while busy)
/// - filled grey: a session whose transcript is still there, full detail available
/// - hollow: archive — the transcript was deleted, only the prompt history remains
struct SessionStatusDot: View {
    let kind: SessionRowPresentation.StatusKind
    @State private var isPulsing = false

    private let diameter: CGFloat = 7

    var body: some View {
        Group {
            switch kind {
            case .liveBusy:
                Circle()
                    .fill(Color.green)
                    .opacity(isPulsing ? 0.3 : 1)
                    .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: isPulsing)
                    .onAppear { isPulsing = true }
            case .liveIdle:
                Circle().fill(Color.green)
            case .transcript:
                Circle().fill(Color.secondary.opacity(0.55))
            case .archive:
                Circle().strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)
            }
        }
        .frame(width: diameter, height: diameter)
    }
}


/// Inline project-folder editor, in place of the row's title. Mirrors `RenameField`.
///
/// The move is metadata inside Chatbrain — the transcript on disk is never touched — so the hint
/// says what actually happens. Enter commits, Escape cancels, an empty field resets to the folder
/// the transcript records.
private struct RowProjectField: View {
    let session: SessionSummary
    let timeLabel: SessionTimeLabel

    @Environment(SessionStore.self) private var store
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SessionStatusDot(kind: SessionRowPresentation.statusKind(for: session))
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 2) {
                TextField(
                    "Project folder path",
                    text: Binding(get: { store.projectDraft }, set: { store.projectDraft = $0 })
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .focused($isFocused)
                .onSubmit { store.commitEditProjectFolder() }
                .onExitCommand { store.cancelEditProjectFolder() }
                .onAppear { isFocused = true }
                .onChange(of: isFocused) { _, focused in
                    if !focused { store.commitEditProjectFolder() }
                }

                Text("Enter to move · Esc to cancel · empty resets to the recorded folder")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Text(timeLabel.text(for: session))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .padding(.top, 1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
    }
}

