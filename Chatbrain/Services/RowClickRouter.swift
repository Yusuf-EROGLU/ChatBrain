import AppKit

/// Decides what a click on a row means: one click copies the resume command, two open the
/// session in a terminal.
///
/// **Why the click count and not a SwiftUI gesture.** `TapGesture(count: 2)` — whether combined
/// with `exclusively(before:)` or stacked as a second `onTapGesture` — can only admit a single
/// tap once the double-click interval has expired, because until then the tap might still turn
/// into a double. That would delay copying by half a second, and copying is the action used most.
///
/// Measured instead: a `.plain` SwiftUI `Button` fires its action **once per click**, and inside
/// the action `NSApp.currentEvent` is the `leftMouseUp` that triggered it, carrying `clickCount`
/// 1 and then 2. So the first click copies immediately and the second adds the terminal on top of
/// it — nothing waits, and the two actions never race.
///
/// A side effect worth stating: a double click copies *and* opens. That is deliberate. The
/// command is on the clipboard either way, which costs nothing and is occasionally useful.
enum RowClickRouter {
    enum Action: Equatable {
        case copyResumeCommand
        case openInTerminal
        /// The third or later click of one burst. The second click already opened a window;
        /// acting on every further click would stack them up.
        case ignore
    }

    static func action(clickCount: Int?) -> Action {
        // No mouse event — the row was activated from the keyboard. That is a plain click.
        guard let clickCount else { return .copyResumeCommand }
        if clickCount >= 3 { return .ignore }
        return clickCount == 2 ? .openInTerminal : .copyResumeCommand
    }

    /// The click count of the event being dispatched right now, or `nil` when it is not a mouse
    /// event.
    ///
    /// The type is checked first because `NSEvent.clickCount` **raises an exception** on a
    /// non-mouse event: a row activated with the keyboard would otherwise take the app down.
    static func clickCount(of event: NSEvent?) -> Int? {
        guard let event else { return nil }
        switch event.type {
        case .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp:
            return event.clickCount
        default:
            return nil
        }
    }

    /// Read inside a button's action, where the event being dispatched is the click that ran it.
    @MainActor
    static func currentClickCount() -> Int? {
        clickCount(of: NSApplication.shared.currentEvent)
    }
}
