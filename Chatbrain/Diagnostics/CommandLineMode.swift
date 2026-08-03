import AppKit
import Foundation

/// Diagnostic modes that can be invoked from a terminal, outside the app's normal menu bar
/// behaviour.
///
/// They exist for development and verification; nothing here is reachable in normal use.
/// - `--selftest`: confirms LSUIElement is in effect and the menu bar item was installed.
/// - `--dump`: prints the raw result of scanning `~/.claude`.
/// - `--rows`: prints the list as the UI will show it (groups plus row texts).
/// - `--paneltest`: clicks the menu bar button and confirms the panel opens and fills.
/// - `--cachetest`: measures cold/warm scans and FTS5 search in a temporary cache.
/// - `--detail [id-prefix]`: prints the summary and flow the detail view will show.
/// - `--apitest`: verifies the AI summary path without reaching the network.
/// - `--summarize <id-prefix>`: makes a **real** API call with the stored key.
/// - `--hardening`: verifies resilience against corrupt, truncated and missing files.
/// - `--watchtest`: measures the write → list-updated latency.
/// - `--termtest`: verifies the double click → terminal path (one terminal window will open).
/// - `--live`: prints every session record and why it does or does not get a green dot.
enum CommandLineMode: String {
    case selfTest = "--selftest"
    case dump = "--dump"
    case rows = "--rows"
    case panelTest = "--paneltest"
    case cacheTest = "--cachetest"
    case detail = "--detail"
    case apiTest = "--apitest"
    case summarize = "--summarize"
    case hardening = "--hardening"
    case watchTest = "--watchtest"
    case terminalTest = "--termtest"
    case live = "--live"

    /// Resolves the diagnostic mode from the arguments. During test runs (`xcodebuild test`)
    /// XCTest passes its own arguments, so nothing matches here and it returns nil.
    static var current: CommandLineMode? {
        for argument in CommandLine.arguments.dropFirst() {
            if let mode = CommandLineMode(rawValue: argument) { return mode }
        }
        return nil
    }

    /// The value immediately following the mode (e.g. `--detail 3fd9a1c8`).
    var value: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: rawValue),
              index + 1 < arguments.count
        else { return nil }
        let next = arguments[index + 1]
        return next.hasPrefix("--") ? nil : next
    }
}

/// `--selftest`: inspects the window hierarchy to prove the menu bar item was installed.
/// Prints the result and exits with the appropriate status code.
enum SelfTest {
    static func run() {
        // MenuBarExtra's NSStatusItem is created right after the scene is installed; giving the
        // run loop one turn lets the window list fill in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            var failures: [String] = []

            let policy = NSApplication.shared.activationPolicy()
            let policyName: String
            switch policy {
            case .accessory: policyName = "accessory"
            case .regular: policyName = "regular"
            case .prohibited: policyName = "prohibited"
            @unknown default: policyName = "unknown"
            }
            print("activationPolicy: \(policyName)")
            if policy != .accessory {
                failures.append("activationPolicy is not accessory (LSUIElement had no effect)")
            }

            let windowClasses = NSApplication.shared.windows.map { String(describing: type(of: $0)) }
            print("window count: \(windowClasses.count)")
            for name in windowClasses {
                print("  - \(name)")
            }
            let hasStatusBarWindow = windowClasses.contains { $0.localizedCaseInsensitiveContains("statusbar") }
            print("menu bar window: \(hasStatusBarWindow ? "PRESENT" : "MISSING")")
            if !hasStatusBarWindow {
                failures.append("no NSStatusBarWindow found (the menu bar item was not installed)")
            }

            // An LSUIElement app should have no visible ordinary window.
            let visibleOrdinaryWindows = NSApplication.shared.windows.filter { window in
                window.isVisible && !String(describing: type(of: window)).localizedCaseInsensitiveContains("statusbar")
            }
            print("visible ordinary windows: \(visibleOrdinaryWindows.count)")
            if !visibleOrdinaryWindows.isEmpty {
                failures.append("there is a visible ordinary window, which an LSUIElement app should not have")
            }

            if failures.isEmpty {
                print("SELFTEST: PASSED")
                exit(0)
            } else {
                print("SELFTEST: FAILED")
                for failure in failures { print("  ! \(failure)") }
                exit(1)
            }
        }
    }
}
