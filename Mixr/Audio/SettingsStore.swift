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

    /// Settings as saved, checked at this boundary: an entry that does not decode is dropped on
    /// its own (the others are kept), and volumes are clamped with `AppVolume.clampedVolume`.
    func load() -> [String: AppVolume] {
        guard let data = defaults.data(forKey: Self.key),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return [:] }
        return entries.compactMapValues { entry in
            guard var value = entry.value else { return nil }
            value.volume = AppVolume.clampedVolume(value.volume)
            return value
        }
    }

    /// One saved app, nil when its JSON is not a valid `AppVolume`.
    private struct Entry: Decodable {
        let value: AppVolume?
        init(from decoder: Decoder) throws {
            value = try? AppVolume(from: decoder)
        }
    }

    func save(_ settings: [String: AppVolume]) {
        let persistent = settings.filter { !$0.key.hasPrefix("pid:") && !$0.value.isDefault }
        guard let data = try? JSONEncoder().encode(persistent) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
