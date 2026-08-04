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
    /// The first `byteCount` bytes of the file. A trailing partial line is dropped.
    static func head(of url: URL, byteCount: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: byteCount) else { return Data() }

        let fileSize = FileStamp.read(url)?.size ?? 0
        guard Int64(data.count) < fileSize else { return data } // whole file read, no cut line
        guard let lastNewline = data.lastIndex(of: UInt8(0x0A)) else { return Data() }
        return data[data.startIndex...lastNewline]
    }

    /// The last `byteCount` bytes of the file. A leading partial line is dropped.
    static func tail(of url: URL, byteCount: Int) throws -> Data {
        let fileSize = Int(FileStamp.read(url)?.size ?? 0)
        guard fileSize > 0 else { return Data() }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let offset = max(0, fileSize - byteCount)
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.readToEnd() else { return Data() }

        guard offset > 0 else { return data } // read from the start, no cut line
        guard let firstNewline = data.firstIndex(of: UInt8(0x0A)) else { return Data() }
        return data[data.index(after: firstNewline)...]
    }
}
