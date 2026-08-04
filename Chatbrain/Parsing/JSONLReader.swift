import Foundation

/// Reads JSONL files line by line.
///
/// The file is opened memory-mapped, so even a 6.7 MB transcript is not copied into RAM.
/// Malformed or excessively long lines are skipped silently: one bad line must not cost us
/// the whole file.
enum JSONLReader {
    /// Upper bound for a single line. Anything larger is skipped — in practice only huge
    /// tool outputs reach that size, and we don't need them.
    static let maxLineBytes = 8 * 1024 * 1024

    private static let newline = UInt8(0x0A)

    /// Decodes every line in the file as JSON and hands it back as a dictionary.
    /// - Parameter body: return `false` to stop reading early.
    static func forEachObject(
        in url: URL,
        body: ([String: Any]) throws -> Bool
    ) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try forEachObject(in: data, body: body)
    }

    /// Decodes the lines in an in-memory block.
    /// If the block was taken from the middle of a file, dropping the partial first and last
    /// lines is the **caller's** responsibility (see `ChunkedRead`).
    static func forEachObject(
        in data: Data,
        body: ([String: Any]) throws -> Bool
    ) throws {
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let lineEnd = data[lineStart...].firstIndex(of: newline) ?? data.endIndex
            defer { lineStart = lineEnd < data.endIndex ? data.index(after: lineEnd) : data.endIndex }

            let length = data.distance(from: lineStart, to: lineEnd)
            // `length > 1` is an optimisation, not a rule: a zero- or one-byte line cannot be a
            // JSON object, so `JSONSerialization` rejects it a few lines below anyway. Removing it
            // changes no behaviour, which a mutation round confirmed — stated here so nobody writes
            // a test pinning a guarantee it does not provide. `maxLineBytes` **is** a rule: without
            // it a single huge tool-output line would be copied into memory.
            guard length > 1, length <= maxLineBytes else { continue }

            // The slice is copied: JSONSerialization does not work reliably with Data slices
            // whose indices don't start at zero.
            let lineData = Data(data[lineStart..<lineEnd])
            guard
                let parsed = try? JSONSerialization.jsonObject(with: lineData),
                let object = parsed as? [String: Any]
            else { continue }

            if try body(object) == false { return }
        }
    }
}

/// Helper for reading only the head or the tail of a file.
///
/// Measured during exploration: in the largest transcript (6.7 MB) the last 40 lines are
/// under 110 KB, and the `ai-title` / `custom-title` / `last-prompt` lines are **always**
/// within the last ~20 lines. So getting the title out of a very large file does not require
/// scanning all of it.
enum ChunkedRead {
    /// How far the window may grow while looking for a line boundary.
    ///
    /// A single line longer than the requested chunk used to make these return **nothing**: no
    /// newline in the window meant no complete line, so `head` lost the `cwd` and the first prompt
    /// and `tail` lost the title, silently. One pasted prompt bigger than the chunk was enough.
    /// Growing the window past the offending line costs a larger read exactly once, and only on
    /// files that already took the head+tail path. The bound is `JSONLReader.maxLineBytes`, because
    /// a line longer than that is skipped by the reader anyway — so growing further could not
    /// produce anything to parse.
    static var maximumGrowth: Int { JSONLReader.maxLineBytes }

    /// The first `byteCount` bytes of the file. A trailing partial line is dropped.
    ///
    /// If the first line alone fills the window, the window grows until a newline is found, so the
    /// lines *after* the long one are still read.
    static func head(of url: URL, byteCount: Int) throws -> Data {
        // The handle is opened first so a **missing or unreadable** file throws, and the index build
        // counts it as a failed transcript. Checking the size first would turn a deleted file into
        // an empty parse, which the list would show as a session with nothing in it and nobody would
        // be told. An **existing but empty** file is a different thing and is simply empty.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = FileStamp.read(url)?.size ?? 0
        guard fileSize > 0 else { return Data() }

        var wanted = byteCount
        let limit = byteCount + maximumGrowth
        while true {
            try handle.seek(toOffset: 0)
            guard let data = try handle.read(upToCount: wanted) else { return Data() }

            // The whole file fits, so there is no cut line to drop.
            if Int64(data.count) >= fileSize { return data }

            if let lastNewline = data.lastIndex(of: UInt8(0x0A)) {
                return data[data.startIndex...lastNewline]
            }
            // No line boundary yet: one line is longer than the window.
            guard wanted < limit else { return Data() }
            wanted = min(limit, wanted * 4)
        }
    }

    /// The last `byteCount` bytes of the file. A leading partial line is dropped.
    ///
    /// If the last line alone fills the window, the window grows backwards until a newline is
    /// found, so the title lines at the end of the file are still read.
    static func tail(of url: URL, byteCount: Int) throws -> Data {
        // Same order as `head`, for the same reason: missing throws, empty is empty.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = Int(FileStamp.read(url)?.size ?? 0)
        guard fileSize > 0 else { return Data() }

        var wanted = byteCount
        let limit = byteCount + maximumGrowth
        while true {
            let offset = max(0, fileSize - wanted)
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.readToEnd() else { return Data() }

            // Read from the start of the file, so there is no cut line to drop.
            if offset == 0 { return data }

            // Finding *a* newline is not enough. When the window lands entirely inside an
            // over-long last line, the only boundary in it is the file's own trailing newline, and
            // everything after that is empty — which looks like success and returns nothing. So the
            // window also grows while the remainder is empty.
            if let firstNewline = data.firstIndex(of: UInt8(0x0A)) {
                let remainder = data[data.index(after: firstNewline)...]
                if !remainder.isEmpty { return remainder }
            }
            guard wanted < limit else { return Data() }
            wanted = min(limit, wanted * 4)
        }
    }
}
