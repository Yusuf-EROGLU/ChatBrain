import AppKit

/// Thin wrapper over the system pasteboard.
///
/// It exists so `SessionStore` can offer a copy action without importing AppKit itself —
/// the store stays a data type, and the one place that touches the pasteboard is visible.
enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
