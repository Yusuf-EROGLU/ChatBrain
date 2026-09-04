import Foundation

/// Makes project labels unique when two folders share a last path component.
///
/// The list shows the last component of the project path — usually enough. But a repo can live at
/// two places at once (an old checkout, a worktree, and the new monorepo copy all ending in
/// `YousicianCore`), and then one bare "YousicianCore" in the filter menu hides three different
/// folders. This stamps each row with the **shortest trailing path fragment that tells the
/// colliding folders apart** (`Yousician-App/YousicianCore`, `WorkTree/YousicianCore`,
/// `apps/YousicianCore`), and leaves every non-colliding project as the plain last component.
///
/// It runs over the whole list because uniqueness is a property of the set, not of one row, and it
/// reads `projectPath` — which already carries any user reassignment — so a moved session is
/// disambiguated against its new home.
enum ProjectDisambiguator {
    /// Stamps `projectDisplayLabel` on every session. Empty stamp means "no collision, fall back to
    /// the plain label".
    static func stamp(_ sessions: inout [SessionSummary]) {
        let labels = labels(forPaths: Set(sessions.compactMap { $0.projectPath?.nilIfEmpty }))
        for index in sessions.indices {
            if let path = sessions[index].projectPath?.nilIfEmpty {
                sessions[index].projectDisplayLabel = labels[path] ?? ""
            } else {
                sessions[index].projectDisplayLabel = ""
            }
        }
    }

    /// Maps each colliding path to its distinguishing label. Paths whose last component is unique
    /// are left out — those rows keep their plain `projectLabel` (which handles `~` and the like).
    static func labels(forPaths paths: Set<String>) -> [String: String] {
        var result: [String: String] = [:]
        let byLastComponent = Dictionary(grouping: paths) { segments($0).last ?? $0 }
        for (_, group) in byLastComponent where group.count > 1 {
            for path in group {
                result[path] = distinguishingSuffix(of: path, within: group)
            }
        }
        return result
    }

    /// The fewest trailing segments of `path` that no other member of `group` shares.
    ///
    /// Guaranteed to terminate: the paths in a group are distinct, so at worst the whole path is
    /// unique.
    static func distinguishingSuffix(of path: String, within group: [String]) -> String {
        let segs = segments(path)
        var k = 1
        while k < segs.count {
            let suffix = Array(segs.suffix(k))
            let shared = group.filter { Array(segments($0).suffix(k)) == suffix }.count
            if shared == 1 { break }
            k += 1
        }
        return segs.suffix(k).joined(separator: "/")
    }

    static func segments(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }
}
