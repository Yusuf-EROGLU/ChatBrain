import SwiftUI

@main
struct ChatbrainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = SessionStore.shared
    @State private var settings = AppSettings.shared
    @State private var aiSummary = AISummaryService.shared

    var body: some Scene {
        MenuBarExtra("Chatbrain", systemImage: "brain") {
            MenuBarView()
                .environment(store)
                .environment(settings)
                .environment(aiSummary)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        switch CommandLineMode.current {
        case .selfTest:
            SelfTest.run()
            return
        case .dump:
            DumpReport.run()
        case .rows:
            RowsReport.run()
        case .panelTest:
            PanelTest.run()
        case .cacheTest:
            CacheTest.run()
        case .detail:
            DetailReport.run(sessionIdPrefix: CommandLineMode.detail.value)
        case .apiTest:
            ApiTest.run()
        case .summarize:
            SummarizeReport.run(sessionIdPrefix: CommandLineMode.summarize.value)
        case .hardening:
            HardeningTest.run()
        case .watchTest:
            WatchTest.run()
        case .terminalTest:
            TerminalTest.run()
        case .live:
            LiveReport.run()
        case nil:
            break
        }

        // The scan starts at launch so the panel is ready when it opens; measured, the whole
        // corpus (measured 2026-08-04: 38.6 MB / 161 sessions) takes 0.41 s — too long to leave
        // the panel is opened.
        SessionStore.shared.loadIfNeeded()
    }
}
