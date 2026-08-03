import CoreServices
import Foundation

/// Watches for changes under `~/.claude` and refreshes the list.
///
/// **Why throttle and not debounce:** a classic trailing-edge debounce fires "N seconds after
/// the changes stop". But an active Claude Code session writes continuously for minutes (every
/// tool call appends a line to the transcript) — the changes never stop, so the debounce never
/// fires and the list is never updated. Hence the throttling behaviour: **the first change is
/// reflected immediately**, after which it refreshes at most once per `minimumInterval`. That
/// keeps it live while bounding the write load.
final class FolderWatcher {
    /// The shortest interval between two refreshes.
    let minimumInterval: TimeInterval
    /// FSEvents' own coalescing latency.
    let eventLatency: TimeInterval

    private let root: URL
    private let onChange: () -> Void
    private let queue = DispatchQueue(label: "com.yusuf.chatbrain.folderwatcher")

    private var stream: FSEventStreamRef?
    /// Guarded by `queue`.
    private var lastFire: DispatchTime?
    private var scheduled = false
    private(set) var isRunning = false

    /// For diagnostics and tests only: how many times it fired, how many events the filter
    /// discarded.
    private(set) var fireCount = 0
    private(set) var ignoredEventCount = 0

    init(
        root: URL,
        minimumInterval: TimeInterval = 1.5,
        eventLatency: TimeInterval = 0.3,
        onChange: @escaping () -> Void
    ) {
        self.root = root
        self.minimumInterval = minimumInterval
        self.eventLatency = eventLatency
        self.onChange = onChange
    }

    deinit {
        stopStream()
    }

    // MARK: - Start / stop

    func start() {
        queue.sync {
            guard stream == nil else { return }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let flags = UInt32(
                kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagNoDefer
            )

            guard let created = FSEventStreamCreate(
                nil,
                Self.eventCallback,
                &context,
                [root.path] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                eventLatency,
                flags
            ) else { return }

            stream = created
            FSEventStreamSetDispatchQueue(created, queue)
            FSEventStreamStart(created)
            isRunning = true
        }
    }

    func stop() {
        stopStream()
    }

    private func stopStream() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            isRunning = false
            scheduled = false
        }
    }

    // MARK: - Events

    private static let eventCallback: FSEventStreamCallback = { _, info, count, paths, _, _ in
        guard let info else { return }
        let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()

        // With `kFSEventStreamCreateFlagUseCFTypes` the paths arrive as a CFArray<CFString>.
        let pathList = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
        watcher.handle(paths: Array(pathList.prefix(count)))
    }

    /// Called on `queue`.
    private func handle(paths: [String]) {
        let relevant = paths.filter { Self.isRelevant($0) }
        ignoredEventCount += paths.count - relevant.count
        guard !relevant.isEmpty else { return }
        scheduleFire()
    }

    /// The paths we care about. Under `~/.claude` there are folders such as `telemetry/`,
    /// `shell-snapshots/` and `paste-cache/` that change often but have nothing to do with the
    /// list; they are not treated as a reason to refresh.
    static func isRelevant(_ path: String) -> Bool {
        if path.hasSuffix("history.jsonl") { return true }
        if path.contains("/projects/") || path.hasSuffix("/projects") { return true }
        if path.contains("/sessions/") || path.hasSuffix("/sessions") { return true }
        return false
    }

    /// Throttle: the first change immediately, then at most once per `minimumInterval`.
    private func scheduleFire() {
        let now = DispatchTime.now()

        guard let lastFire else {
            fire(at: now)
            return
        }

        let elapsed = Double(now.uptimeNanoseconds - lastFire.uptimeNanoseconds) / 1_000_000_000
        if elapsed >= minimumInterval {
            fire(at: now)
            return
        }

        guard !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: lastFire + minimumInterval) { [weak self] in
            guard let self, self.stream != nil else { return }
            self.scheduled = false
            self.fire(at: .now())
        }
    }

    private func fire(at time: DispatchTime) {
        lastFire = time
        fireCount += 1
        onChange()
    }

    // MARK: - Test hooks

    /// Lets tests and the `--hardening` diagnostic exercise the throttling logic without waiting
    /// on FSEvents.
    ///
    /// Deliberately **not** behind `#if DEBUG`: the diagnostic modes ship in every configuration,
    /// and guarding this broke the Release build.
    func simulateEventsForTesting(paths: [String]) {
        queue.sync { handle(paths: paths) }
    }
}
