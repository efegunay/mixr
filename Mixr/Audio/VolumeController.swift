import CoreAudio
import Darwin
import Observation
import os

/// Per-app volume, mute and output device, kept for the life of the app run (persistence is milestone 4).
struct AppVolume: Equatable {
    /// 0...1, where 1 is the app's original level.
    var volume: Float32 = 1
    var isMuted = false
    /// Output device UID; nil follows the system default output.
    var outputUID: String?

    var isDefault: Bool { volume >= 1 && !isMuted && outputUID == nil }
    var effectiveGain: Float32 { isMuted ? 0 : volume }
}

/// Owns one `ProcessTap` per app the user has changed. An app is only tapped once its volume,
/// mute or output device changes; after that the tap stays (at gain 1 when set back to 100%) until the app quits.
@MainActor
@Observable
final class VolumeController {
    private(set) var settings: [String: AppVolume] = [:]
    private(set) var errors: [String: String] = [:]

    @ObservationIgnored private var taps: [String: ProcessTap] = [:]
    @ObservationIgnored private var knownPIDs: [String: pid_t] = [:]
    @ObservationIgnored private var reportedShortBuffers: [String: Int] = [:]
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

    /// Routes the app to a device (nil = system default). Builds the new tap and aggregate
    /// first and only then stops the old ones, so the app is never briefly unmuted on the
    /// default device during the switch (a few milliseconds may play on both devices).
    func setOutput(_ uid: String?, for app: AudioApp) {
        let previous = setting(for: app)
        guard previous.outputUID != uid else { return }
        var value = previous
        value.outputUID = uid
        settings[app.id] = value
        if taps[app.id] != nil || !value.isDefault, !applyTap(for: app) {
            // Keep the picker truthful: the old tap (if any) still plays to the old device.
            settings[app.id] = previous
        }
    }

    /// Called whenever the list of apps playing audio changes.
    func appsChanged(_ apps: [AudioApp]) {
        let current = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        for (id, tap) in taps {
            if let app = current[id] {
                // A new helper process started playing: replace the tap with one that includes it.
                if !Set(app.processObjectIDs).isSubset(of: tap.processObjectIDs) {
                    applyTap(for: app)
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

    /// Logs taps whose input delivered fewer frames than the output needed (partial
    /// deliveries; it does not prove resampling works). Called from a slow main-thread timer.
    func logShortBuffers() {
        for (id, tap) in taps where tap.shortBufferCount > reportedShortBuffers[id, default: 0] {
            reportedShortBuffers[id] = tap.shortBufferCount
            logger.notice("Tap \(id, privacy: .public): \(tap.shortBufferCount) IO cycles with fewer tap frames than output frames")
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

    /// Starts a tap for the app with its current settings, replacing any existing one only
    /// after the new one runs. On failure the old tap (if any) keeps running.
    @discardableResult
    private func applyTap(for app: AudioApp) -> Bool {
        let value = setting(for: app)
        let tap = ProcessTap(processObjectIDs: app.processObjectIDs, outputUID: value.outputUID, gain: value.effectiveGain)
        do {
            try tap.start(name: app.name)
            taps.updateValue(tap, forKey: app.id)?.stop()
            errors[app.id] = nil
            logger.notice("Tapping \(app.name, privacy: .public) (\(app.processObjectIDs.count) process objects)")
            return true
        } catch {
            errors[app.id] = String(describing: error)
            logger.error("Tap for \(app.name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private func removeTap(for id: String) {
        taps.removeValue(forKey: id)?.stop()
        reportedShortBuffers[id] = nil
    }
}
