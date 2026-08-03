import Foundation

/// Folds search text so that Turkish spellings match their ASCII equivalents.
///
/// **This is about the data, not the UI language.** The transcripts on this machine are written
/// in Turkish, so search has to bridge accented and unaccented spellings regardless of what
/// language the interface is in. To drop it, delete `turkishMap` and this type becomes a plain
/// diacritic fold.
///
/// Why the stock options are not enough:
/// - `.diacriticInsensitive` does not fold **ı**. `ı` (U+0131) is not an accented `i`, it is a
///   separate letter, so a search for "arastir" would never find "araştır".
/// - Lowercasing with a Turkish locale works in the opposite direction: `I` becomes `ı`,
///   whereas we want both to collapse to `i`.
///
/// So the Turkish-specific letters are mapped explicitly first, then the text is lowercased
/// with a locale-independent rule, and finally any remaining accents (â, é and friends) are
/// folded.
///
/// The `search_fold` column of the SQLite FTS5 table is produced with the same function, so
/// in-memory search and indexed search return the same results.
enum SearchFold {
    private static let invariantLocale = Locale(identifier: "en_US_POSIX")

    private static let turkishMap: [Character: Character] = [
        "İ": "i", "I": "i", "ı": "i",
        "Ğ": "g", "ğ": "g",
        "Ş": "s", "ş": "s",
        "Ç": "c", "ç": "c",
        "Ö": "o", "ö": "o",
        "Ü": "u", "ü": "u",
    ]

    static func fold(_ text: String) -> String {
        var mapped = ""
        mapped.reserveCapacity(text.count)
        for character in text {
            mapped.append(turkishMap[character] ?? character)
        }
        return mapped
            .lowercased(with: invariantLocale)
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Looks for the folded query inside folded text.
    /// An empty or whitespace-only query matches everything — not nothing.
    static func matches(foldedHaystack: String, query: String) -> Bool {
        let folded = fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty else { return true }
        return foldedHaystack.contains(folded)
    }
}
