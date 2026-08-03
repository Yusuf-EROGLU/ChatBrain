import Foundation

/// `--watchtest`: measures the live-refresh **write → list updated** latency.
///
/// It sets up a temporary `~/.claude`-like root and works with a real FSEvents stream; the
/// user's own `~/.claude` folder is untouched. What it measures is the claim that the list
/// should update within 1-2 seconds.
///
/// Note: the main thread is not blocked. The measurement runs in a `@MainActor` task and calls
/// `exit()` when done — waiting on main with a semaphore meant the MainActor task could never
/// run (the task needs main, and main was parked on the semaphore).
@MainActor
enum WatchTest {
    private static let roundCount = 4
    private static let targetLatencyMs: Double = 2000

    static func run() {
        Task { @MainActor in
            await measure()
        }
    }

    private static func measure() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatbrain-watchtest-\(getpid())", isDirectory: true)
        let projectDirectory = root.appendingPathComponent("projects/-tmp-proje", isDirectory: true)
        try? FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)

        var failures: [String] = []
        var latencies: [Double] = []

        // First session: it should exist before the watcher starts.
        write(prompt: "first session question", to: projectDirectory, index: 0)

        let store = SessionStore(paths: ClaudePaths(root: root), cache: nil)
        store.loadIfNeeded()
        await store.waitForLoadForTesting()

        print("=== LIVE REFRESH LATENCY ===")
        print("root      : \(root.path)")
        print("starting  : \(store.allSessions.count) sessions")
        print("")

        // A brief moment for the FSEvents stream to be set up.
        try? await Task.sleep(for: .milliseconds(600))

        for round in 1...roundCount {
            let expected = store.allSessions.count + 1
            let clock = DispatchTime.now()
            write(prompt: "question for round \(round)", to: projectDirectory, index: round)

            let deadline = Date().addingTimeInterval(10)
            while store.allSessions.count < expected, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }

            let latency = Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000
            if store.allSessions.count >= expected {
                latencies.append(latency)
                print(String(format: "round %d: %6.0f ms → %d sessions", round, latency, store.allSessions.count))
            } else {
                failures.append("round \(round): did not update within 10 seconds")
                print("round \(round): DID NOT UPDATE")
            }
        }

        print("")
        print("watcher fires: \(store.watcherFireCount)")
        if store.watcherFireCount == 0 {
            failures.append("the watcher never fired")
        }

        if let worst = latencies.max() {
            let average = latencies.reduce(0, +) / Double(latencies.count)
            print(String(format: "average: %.0f ms, worst: %.0f ms  (target ≤ %.0f ms)",
                         average, worst, targetLatencyMs))
            if worst > targetLatencyMs {
                failures.append(String(format: "worst latency %.0f ms, target %.0f ms", worst, targetLatencyMs))
            }
        } else {
            failures.append("no measurement could be taken")
        }

        store.stopWatching()
        try? FileManager.default.removeItem(at: root)

        print("")
        if failures.isEmpty {
            print("WATCHTEST: PASSED")
            exit(0)
        }
        print("WATCHTEST: FAILED")
        for failure in failures { print("  ! \(failure)") }
        exit(1)
    }

    private nonisolated static func write(prompt: String, to directory: URL, index: Int) {
        let sessionId = String(format: "%08x-1111-2222-3333-444444444444", index)
        let line = """
            {"type":"user","promptSource":"typed","uuid":"u\(index)",\
            "message":{"role":"user","content":"\(prompt)"}}
            """
        try? (line + "\n").write(
            to: directory.appendingPathComponent("\(sessionId).jsonl"),
            atomically: true,
            encoding: .utf8
        )
    }
}
