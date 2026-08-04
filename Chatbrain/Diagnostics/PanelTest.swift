import AppKit
import SwiftUI
import Foundation

/// `--paneltest`: clicks the menu bar button programmatically and verifies the panel really
/// opens, is the expected size, and produces content.
///
/// Without screen-recording permission this is the way to prove end to end that the panel
/// works: the `NSStatusItem`'s button is located, `performClick` is called, then the resulting
/// window is measured.
@MainActor
enum PanelTest {
    static func run() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let button = findStatusBarButton() else {
                print("PANELTEST: FAILED — menu bar button not found")
                exit(1)
            }
            print("menu bar button: \(type(of: button))  frame=\(shortFrame(button.frame))")

            // If the app isn't frontmost the panel closes the moment it opens, so we activate
            // first in order to measure anything.
            NSApplication.shared.activate(ignoringOtherApps: true)

            let windowsBefore = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
            button.performClick(nil)

            // Wait one turn for the panel to be built and SwiftUI to finish its first layout.
            // Visibility is sampled at two points: an app launched from a terminal may not be
            // granted activation, and the panel can close right after opening. Clicking again
            // **closes** it (the button toggles), so instead of retrying we record the
            // observation.
            var everVisible = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                everVisible = panelWindows(excluding: windowsBefore).contains { $0.isVisible }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let visibleNow = panelWindows(excluding: windowsBefore).contains { $0.isVisible }
                inspect(windowsBefore: windowsBefore, everVisible: everVisible || visibleNow)
            }
        }
    }

    private static func panelWindows(excluding windowsBefore: Set<ObjectIdentifier>) -> [NSWindow] {
        NSApplication.shared.windows.filter { window in
            let isNew = !windowsBefore.contains(ObjectIdentifier(window))
            let isStatusBar = String(describing: type(of: window))
                .localizedCaseInsensitiveContains("statusbar")
            return (isNew || window.isVisible) && !isStatusBar
        }
    }

    private static func inspect(windowsBefore: Set<ObjectIdentifier>, everVisible: Bool) {
        var failures: [String] = []

        let panels = panelWindows(excluding: windowsBefore)

        print("candidate panel windows: \(panels.count)")
        for panel in panels {
            let subviewCount = panel.contentView.map { countSubviews($0) } ?? 0
            print("  - \(type(of: panel))  frame=\(shortFrame(panel.frame))  subviews=\(subviewCount)")
        }

        // Visibility is **informational**: macOS does not always grant activation to an app
        // launched from a terminal, and the panel closes when it loses focus. That problem does
        // not exist when the user clicks the icon themselves. So the hard assertions rest on
        // the panel being built, being the right size, and producing content.
        print("panel became visible: \(everVisible ? "yes" : "no — activation not granted from the terminal, informational")")

        guard let panel = panels.first(where: { $0.isVisible }) ?? panels.first else {
            failures.append("the panel window was never created")
            report(failures)
            return
        }

        let expectedWidth: CGFloat = 420
        let expectedHeight: CGFloat = 560
        if abs(panel.frame.width - expectedWidth) > 2 {
            failures.append("panel width is \(panel.frame.width), expected \(expectedWidth)")
        }
        if abs(panel.frame.height - expectedHeight) > 2 {
            failures.append("panel height is \(panel.frame.height), expected \(expectedHeight)")
        }

        let subviewCount = panel.contentView.map { countSubviews($0) } ?? 0
        if subviewCount < 10 {
            failures.append("the panel content looks empty (\(subviewCount) subviews)")
        }

        // Read a few of the text views to show the list really filled in.
        let labels = panel.contentView.map { collectTextLabels($0) } ?? []
        print("readable text count: \(labels.count)")
        for label in labels.prefix(12) {
            print("  » \(label)")
        }
        if labels.isEmpty {
            failures.append("there is no text in the panel")
        }


        let store = SessionStore.shared
        print("store state: \(store.state)  sessions=\(store.allSessions.count)")
        print("first paint : \(store.firstPaintSource.rawValue)  "
              + String(format: "%.1f ms", store.firstPaintDuration * 1000))
        print(String(format: "full scan   : %.0f ms  (%d cached, %d parsed)",
                     store.stats.buildDuration * 1000,
                     store.stats.reusedFromCacheCount,
                     store.stats.parsedCount))
        // If a live Claude Code session exists on this machine, `~/.claude` changes constantly,
        // so the counter should be above zero — proof that FSEvents works on real data.
        print("watcher     : \(store.watcherFireCount) fires (\(store.stats.liveCount) live sessions)")

        // Health is printed rather than only asserted: these conditions used to be collected and
        // thrown away, so the value of the line is that a degraded run says so out loud. On a
        // healthy machine it must be empty, which is worth failing on — an unexpected warning here
        // means the cache or a transcript is in a state the user would never be told about.
        let warnings = store.healthWarnings
        print("cache       : \(store.isCacheAvailable ? "available" : "UNAVAILABLE")")
        print("health      : \(warnings.isEmpty ? "no warnings" : "\(warnings.count) warning(s)")")
        for warning in warnings {
            print("  ⚠ \(warning.summary) — \(warning.cause)")
            print("    → \(warning.consequence)")
        }
        if !warnings.isEmpty {
            failures.append("the store reports \(warnings.count) health warning(s); "
                            + "expected none on a working machine")
        }

        if store.state != .loaded {
            failures.append("the store did not load: \(store.state)")
        }
        if store.firstPaintSource == .none {
            failures.append("no data was ever shown")
        }

        failures.append(contentsOf: checkResumeCommandCopy(store: store))

        checkAccessibilityLabels(carrying: failures)
    }

    /// Walks the accessibility tree of the panel's view hierarchy, hosted **off screen**.
    ///
    /// The real status-item panel cannot be used for this: macOS does not always grant activation to
    /// an app launched from a terminal, and an unrendered panel has an empty tree, so the check
    /// would pass or fail for a reason unrelated to labelling. Hosting the same root view in a
    /// window of our own is deterministic, and it reads the same tree VoiceOver does — which is the
    /// only way to tell a real label from a tooltip.
    private static func checkAccessibilityLabels(carrying earlier: [String]) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        let root = MenuBarView()
            .environment(SessionStore.shared)
            .environment(AppSettings.shared)
            .environment(AISummaryService.shared)
        let hosting = NSHostingView(rootView: root)
        window.contentView = hosting
        // SwiftUI does not build a hierarchy for a window that was never ordered in, so the window
        // is shown — placed far off screen, where it cannot be seen or stolen focus from.
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()

        // SwiftUI builds its tree on the next run-loop turn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            // `let`, because this section adds no failures — see the note below on why it cannot.
            let failures = earlier
            let labels = collectAccessibilityLabels(hosting)
            let expected = ["Search sessions", "Show favorites only", "Refresh the session list",
                            "Settings", "Quit Chatbrain", "Filter by project"]
            let found = expected.filter { name in labels.contains { $0.hasPrefix(name) } }

            print("")
            print("=== ACCESSIBILITY (hosted off screen) ===")
            print("labels in the tree : \(labels.count)")
            print("expected controls  : \(found.count)/\(expected.count)")
            for name in expected {
                print("  \(found.contains(name) ? "ok " : "-- ") \(name)")
            }
            for label in labels.prefix(14) where !expected.contains(where: { label.hasPrefix($0) }) {
                print("  +   \(label)")
            }

            // **Informational, never a failure.** SwiftUI does not expose its controls through
            // `NSAccessibilityProtocol` in a hosted-but-unshown hierarchy, so an empty result here
            // means "could not look", not "not labelled" — measured: the only element that surfaces
            // is the NSView-backed project menu. The labels themselves are covered where they can be
            // covered deterministically: `SessionRowPresentation.accessibilityLabel` has unit tests.
            // A real check means turning VoiceOver on and walking the panel, which needs a person.
            if found.count < expected.count {
                print("  (this walk cannot see SwiftUI controls — turn VoiceOver on to check for real)")
            }
            window.close()
            report(failures)
        }
    }

    /// Exercises the row's copy action through the real store and the real pasteboard.
    ///
    /// This is the only way to prove the click path end to end: the unit tests inject a
    /// recorder so they never touch the pasteboard, which leaves the actual `NSPasteboard`
    /// write unverified. The previous clipboard contents are restored afterwards.
    private static func checkResumeCommandCopy(store: SessionStore) -> [String] {
        guard let session = store.allSessions.first else { return [] }

        let previousContents = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let previousContents {
                NSPasteboard.general.setString(previousContents, forType: .string)
            }
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("chatbrain-paneltest-sentinel", forType: .string)

        store.copyResumeCommand(for: session.id)
        let pasted = NSPasteboard.general.string(forType: .string) ?? ""

        print("")
        print("=== ROW CLICK: COPY RESUME COMMAND ===")
        print("session   : \(session.shortId)")
        print("expected  : \(session.resumeCommand)")
        print("clipboard : \(pasted)")
        print("confirming: \(store.didJustCopy(session.id) ? "yes" : "NO")")
        print("(previous clipboard contents are restored)")

        var failures: [String] = []
        if pasted != session.resumeCommand {
            failures.append("the clipboard does not hold the resume command")
        }
        if !store.didJustCopy(session.id) {
            failures.append("the row was not marked as just copied")
        }
        return failures
    }

    private static func report(_ failures: [String]) {
        if failures.isEmpty {
            print("PANELTEST: PASSED")
            exit(0)
        }
        print("PANELTEST: FAILED")
        for failure in failures { print("  ! \(failure)") }
        exit(1)
    }

    // MARK: - Walking the view tree

    private static func findStatusBarButton() -> NSButton? {
        for window in NSApplication.shared.windows
        where String(describing: type(of: window)).localizedCaseInsensitiveContains("statusbar") {
            if let view = window.contentView, let button = firstButton(in: view) {
                return button
            }
        }
        return nil
    }

    private static func firstButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton { return button }
        for subview in view.subviews {
            if let button = firstButton(in: subview) { return button }
        }
        return nil
    }

    private static func countSubviews(_ view: NSView) -> Int {
        1 + view.subviews.reduce(0) { $0 + countSubviews($1) }
    }

    /// SwiftUI texts exist as accessibility elements rather than NSViews, so the walk has to go
    /// through the `accessibilityChildren()` tree instead of the subview tree. Nodes with no
    /// accessibility children fall back to subviews.
    private static func collectTextLabels(_ root: Any, depth: Int = 0) -> [String] {
        guard depth < 40 else { return [] }
        var result: [String] = []
        var children: [Any] = []

        if let element = root as? any NSAccessibilityProtocol {
            if let value = element.accessibilityValue() as? String, isMeaningful(value) {
                result.append(value)
            } else if let label = element.accessibilityLabel(), isMeaningful(label) {
                result.append(label)
            }
            children = element.accessibilityChildren() ?? []
        }

        // If the accessibility tree is empty, fall back to AppKit subviews; walking both would
        // count the same node twice.
        if children.isEmpty, let view = root as? NSView {
            children = view.subviews
        }

        for child in children {
            result.append(contentsOf: collectTextLabels(child, depth: depth + 1))
        }
        return result
    }

    /// Collects `accessibilityLabel` only, ignoring values. `collectTextLabels` prefers the value,
    /// which is right for reading content but wrong for checking that a control is named.
    private static func collectAccessibilityLabels(_ root: Any, depth: Int = 0) -> [String] {
        guard depth < 40 else { return [] }
        var result: [String] = []
        var children: [Any] = []

        if let element = root as? any NSAccessibilityProtocol {
            if let label = element.accessibilityLabel(), isMeaningful(label) {
                result.append(label)
            }
            children = element.accessibilityChildren() ?? []
        }
        if children.isEmpty, let view = root as? NSView {
            children = view.subviews
        }
        for child in children {
            result.append(contentsOf: collectAccessibilityLabels(child, depth: depth + 1))
        }
        return result
    }

    private static func isMeaningful(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func shortFrame(_ rect: NSRect) -> String {
        String(format: "%.0f×%.0f", rect.width, rect.height)
    }
}
