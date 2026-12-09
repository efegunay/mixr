import CoreAudio
import Darwin
import Observation
import os

/// Per-app volume and mute, kept for the life of the app run (persistence is milestone 4).
struct AppVolume: Equatable {
    /// 0...1, where 1 is the app's original level.
    var volume: Float32 = 1
    var isMuted = false

    var isDefault: Bool { volume >= 1 && !isMuted }
    var effectiveGain: Float32 { isMuted ? 0 : volume }
}

/// Owns one `ProcessTap` per app the user has changed. An app is only tapped once its volume
/// or mute changes; after that the tap stays (at gain 1 when set back to 100%) until the app quits.
@MainActor
@Observable
final class VolumeController {
    private(set) var settings: [String: AppVolume] = [:]
    private(set) var errors: [String: String] = [:]

    @ObservationIgnored private var taps: [String: ProcessTap] = [:]
    @ObservationIgnored private var knownPIDs: [String: pid_t] = [:]
    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "VolumeController")

    func setting(for app: AudioApp) -> AppVolume {
        settings[app.id] ?? AppVolume()
    }

    func setVolume(_ volume: Float32, for app: AudioApp) {
        var value = setting(for: app)
        value.volume = min(1, max(0, volume))
        update(value, for: app)
    }

    func toggleMute(for app: AudioApp) {
        var value = setting(for: app)
        value.isMuted.toggle()
        update(value, for: app)
    }

    /// Called whenever the list of apps playing audio changes.
    func appsChanged(_ apps: [AudioApp]) {
        let current = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        for (id, tap) in taps {
            if let app = current[id] {
                // A new helper process started playing: rebuild the tap to include it.
                if !Set(app.processObjectIDs).isSubset(of: tap.processObjectIDs) {
                    removeTap(for: id)
                }
            } else if let pid = knownPIDs[id], kill(pid, 0) != 0, errno == ESRCH {
                // The app quit. A paused app keeps its tap, so resuming is not briefly loud.
                removeTap(for: id)
            }
        }
        for app in apps { knownPIDs[app.id] = app.pid }
        for app in apps where taps[app.id] == nil && !(settings[app.id]?.isDefault ?? true) {
            applyTap(for: app)
        }
    }

    func stopAll() {
        for id in Array(taps.keys) { removeTap(for: id) }
    }

    private func update(_ value: AppVolume, for app: AudioApp) {
        settings[app.id] = value
        if let tap = taps[app.id] {
            tap.setGain(value.effectiveGain)
        } else if !value.isDefault {
            applyTap(for: app)
        }
    }

    private func applyTap(for app: AudioApp) {
        let tap = ProcessTap(processObjectIDs: app.processObjectIDs, gain: setting(for: app).effectiveGain)
        do {
            try tap.start(name: app.name)
            taps[app.id] = tap
            errors[app.id] = nil
            logger.notice("Tapping \(app.name, privacy: .public) (\(app.processObjectIDs.count) process objects)")
        } catch {
            errors[app.id] = String(describing: error)
            logger.error("Tap for \(app.name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func removeTap(for id: String) {
        taps.removeValue(forKey: id)?.stop()
    }
}
