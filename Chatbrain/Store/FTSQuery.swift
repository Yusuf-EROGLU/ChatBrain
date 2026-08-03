import Foundation

/// Turns what the user typed into an FTS5 `MATCH` expression.
///
/// Two things matter here:
/// - Input cannot be handed to FTS5 directly: characters such as `"`, `*`, `-`, `:`, `^` and
///   `(` carry query-syntax meaning, and a string like `fix/cartTotalForDetail` would
///   be a syntax error. So every word is wrapped in double quotes and escaped.
/// - The text is written into the FTS table already folded by `SearchFold`, so the query goes
///   through the same function — that is what makes "guncelle" match "güncelle".
///
/// Words are joined with `AND` and each one gets prefix matching (`*`) — a search field
/// narrows results as you type rather than demanding whole words.
enum FTSQuery {
    /// Returns `nil` when the query contains no usable word (the caller then applies no filter).
    static func expression(for query: String) -> String? {
        let folded = SearchFold.fold(query)
        let tokens = folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else { return nil }

        return tokens
            .map { "\"\(escape($0))\"*" }
            .joined(separator: " AND ")
    }

    /// Inside an FTS5 double-quoted string a `"` is escaped by doubling it.
    private static func escape(_ token: String) -> String {
        token.replacingOccurrences(of: "\"", with: "\"\"")
    }
}
