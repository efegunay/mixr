import Foundation

/// Saves per-app settings by bundle ID in UserDefaults, as JSON.
///
/// Apps without a bundle ID (keyed `pid:<n>`) and apps back at their defaults are not saved.
struct SettingsStore {
    static let key = "appSettings.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [String: AppVolume] {
        guard let data = defaults.data(forKey: Self.key),
              let settings = try? JSONDecoder().decode([String: AppVolume].self, from: data)
        else { return [:] }
        return settings
    }

    func save(_ settings: [String: AppVolume]) {
        let persistent = settings.filter { !$0.key.hasPrefix("pid:") && !$0.value.isDefault }
        guard let data = try? JSONEncoder().encode(persistent) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
