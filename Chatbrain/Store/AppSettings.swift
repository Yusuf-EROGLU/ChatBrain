import Foundation
import Observation

/// The models available for summarizing.
enum SummaryModel: String, CaseIterable, Identifiable {
    case sonnet = "claude-sonnet-5"
    case opus = "claude-opus-5"
    case haiku = "claude-haiku-4-5-20251001"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sonnet: return "Sonnet 5"
        case .opus: return "Opus 5"
        case .haiku: return "Haiku 4.5"
        }
    }

    var note: String {
        switch self {
        case .sonnet: return "balanced — default"
        case .opus: return "most detailed, priciest"
        case .haiku: return "fastest and cheapest"
        }
    }

    static let `default` = SummaryModel.sonnet
}

/// User settings.
///
/// The API key is **not** kept here — it lives in the Keychain (`KeychainStore`). This type
/// only mirrors whether a key exists, so the UI can behave accordingly.
@Observable
@MainActor
final class AppSettings {
    static let shared = AppSettings()

    private enum Key {
        static let model = "summaryModel"
    }

    private let defaults: UserDefaults
    /// Keychain service name. Injectable so tests never touch the real key slot.
    private let keychainService: String

    private(set) var hasAPIKey: Bool

    var model: SummaryModel {
        didSet { defaults.set(model.rawValue, forKey: Key.model) }
    }

    init(
        defaults: UserDefaults = .standard,
        keychainService: String = KeychainStore.anthropicService
    ) {
        self.defaults = defaults
        self.keychainService = keychainService
        model = Self.storedModel(defaults: defaults)
        hasAPIKey = KeychainStore.hasKey(service: keychainService)
    }

    /// Reads the stored model without entering the main actor — for the diagnostic modes.
    nonisolated static func storedModel(defaults: UserDefaults = .standard) -> SummaryModel {
        defaults.string(forKey: Key.model).flatMap(SummaryModel.init(rawValue:)) ?? .default
    }

    // MARK: - API key

    func saveAPIKey(_ value: String) throws {
        try KeychainStore.save(value, service: keychainService)
        hasAPIKey = KeychainStore.hasKey(service: keychainService)
    }

    func deleteAPIKey() throws {
        try KeychainStore.delete(service: keychainService)
        hasAPIKey = false
    }

    /// Reads the key only while a request is being built; it is never held in memory.
    func readAPIKey() -> String? {
        KeychainStore.read(service: keychainService)
    }

    func refreshKeyPresence() {
        hasAPIKey = KeychainStore.hasKey(service: keychainService)
    }
}
