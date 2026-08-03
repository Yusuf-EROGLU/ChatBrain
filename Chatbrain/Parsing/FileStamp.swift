import Foundation

/// A file's size and modification date.
///
/// **Why `URL.resourceValues` is not used:** `NSURL` caches the resource values it reads and
/// returns the stale value on a second read through the same `URL` — even if the file has
/// changed, or has been deleted. Cache invalidation rests on exactly those two fields, so
/// that behaviour caused a silent bug: a changed transcript was treated as unchanged and
/// never re-parsed. `FileManager.attributesOfItem` performs a fresh `stat` on every call.
struct FileStamp: Equatable {
    let size: Int64
    let modified: Date

    static func read(_ path: String) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return FileStamp(size: size, modified: modified)
    }

    static func read(_ url: URL) -> FileStamp? {
        read(url.path)
    }

    /// The modification date is stored as `REAL` in SQLite, so compare with a tolerance
    /// rather than for exact equality.
    func matches(size otherSize: Int64?, modified otherModified: Date?) -> Bool {
        guard let otherSize, let otherModified else { return false }
        return size == otherSize
            && abs(modified.timeIntervalSince1970 - otherModified.timeIntervalSince1970) < 0.001
    }

    /// Short representation used as a cache key.
    var fingerprint: String { "\(size):\(modified.timeIntervalSince1970)" }
}
