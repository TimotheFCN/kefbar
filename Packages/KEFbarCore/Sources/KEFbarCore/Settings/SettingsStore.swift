import Foundation
import os

/// Where ``AppSettings`` are kept.
@MainActor
public protocol SettingsStore: AnyObject {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
}

/// ``SettingsStore`` in `UserDefaults`, as one JSON document under a single key.
///
/// Unreadable data never crashes the app: it is copied aside (`<key>.unreadable`) so it can be
/// recovered, and the app starts with empty settings.
@MainActor
public final class UserDefaultsSettingsStore: SettingsStore {
    public static let key = "KEFbar.settings"
    private let defaults: UserDefaults
    private let key: String
    private var lastSaved: Data?
    private let log = Logger(subsystem: "com.timothefocone.kefbar", category: "Settings")

    public init(defaults: UserDefaults = .standard, key: String = UserDefaultsSettingsStore.key) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: key) else { return AppSettings() }
        do {
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            lastSaved = data
            return settings
        } catch {
            log.error("Unreadable settings, starting fresh: \(String(describing: error), privacy: .public)")
            defaults.set(data, forKey: key + ".unreadable")
            return AppSettings()
        }
    }

    public func save(_ settings: AppSettings) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(settings), data != lastSaved else { return }
        defaults.set(data, forKey: key)
        lastSaved = data
    }
}

/// ``SettingsStore`` in memory (tests, previews).
@MainActor
public final class InMemorySettingsStore: SettingsStore {
    public private(set) var settings: AppSettings
    public private(set) var saveCount = 0

    public init(_ settings: AppSettings = AppSettings()) {
        self.settings = settings
    }

    public func load() -> AppSettings { settings }

    public func save(_ settings: AppSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        saveCount += 1
    }
}
