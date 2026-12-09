import CoreAudio
import Darwin
import Observation
import os

/// Per-app volume, mute and output device. Saved by bundle ID (`SettingsStore`).
struct AppVolume: Equatable, Codable {
    /// 0...1, where 1 is the app's original level.
    var volume: Float32 = 1
    var isMuted = false
    /// Output device UID; nil follows the system default output. Kept while the device is
    /// disconnected, so the app goes back to it when it returns.
    var outputUID: String?
    /// Last known name of `outputUID`, for the picker while the device is disconnected.
    var outputName: String?

    var isDefault: Bool { volume >= 1 && !isMuted && outputUID == nil }
    var effectiveGain: Float32 { isMuted ? 0 : Self.clampedVolume(volume) }

    /// The one rule for volume values from any source (slider, saved JSON): 0...1, and a value
    /// that is not a number (NaN, infinity) falls back to 1, the app's own level, which can be
    /// neither louder than the app nor silent.
    static func clampedVolume(_ value: Float32) -> Float32 {
        guard value.isFinite else { return 1 }
        return min(1, max(0, value))
    }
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
    /// The app each tap was built for, to rebuild it after device changes or wake.
    @ObservationIgnored private var tappedApps: [String: AudioApp] = [:]
    /// Apps playing right now, with their current process objects.
    @ObservationIgnored private var latestApps: [String: AudioApp] = [:]
    @ObservationIgnored private let store: SettingsStore
    /// False while Mixr lacks the System Audio Recording permission (see `setTapsAllowed`).
    @ObservationIgnored private(set) var tapsAllowed = true
    /// False while the permission cannot be read: saved settings are then not applied on their
    /// own, only for apps the user changes in this run (see `setTapsAllowed`).
    @ObservationIgnored private(set) var restoresSavedSettings = true
    /// Apps whose volume, mute or output the user changed since launch.
    @ObservationIgnored private var changedThisRun: Set<String> = []

    init(store: SettingsStore = SettingsStore()) {
        self.store = store
        settings = store.load()
    }
    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "VolumeController")

    func setting(for app: AudioApp) -> AppVolume {
        settings[app.id] ?? AppVolume()
    }

    func setVolume(_ volume: Float32, for app: AudioApp) {
        var value = setting(for: app)
        value.volume = AppVolume.clampedVolume(volume)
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
    func setOutput(_ uid: String?, name: String?, for app: AudioApp) {
        let previous = setting(for: app)
        guard previous.outputUID != uid else { return }
        changedThisRun.insert(app.id)
        var value = previous
        value.outputUID = uid
        value.outputName = uid == nil ? nil : name
        settings[app.id] = value
        defer { store.save(settings) }
        if taps[app.id] != nil || !value.isDefault, !applyTap(for: app) {
            // Keep the picker truthful: the old tap (if any) still plays to the old device.
            settings[app.id] = previous
        }
    }

    /// Called whenever the list of apps playing audio changes.
    func appsChanged(_ apps: [AudioApp]) {
        let current = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        latestApps = current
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
        for app in apps where taps[app.id] == nil && shouldTapOnItsOwn(app) {
            applyTap(for: app)
        }
    }

    /// Brings every tap in line with its settings and the current devices. Runs on device or
    /// default-output changes, every 5 s, and after wake. Rebuilds a tap when its target
    /// device or its drift-compensation choice changed, and retries taps that failed, so a
    /// rebuild that failed (e.g. devices not ready right after wake) is not left silent.
    func reconcile() {
        let defaultUID = Self.defaultOutputUID()
        for (id, tap) in taps {
            guard let app = latestApps[id] ?? tappedApps[id] else { continue }
            let target = Self.routeTarget(
                chosen: setting(for: app).outputUID,
                isConnected: { AudioObjectID.device(withUID: $0) != nil },
                defaultUID: defaultUID
            )
            var reason: String?
            if tap.playingToUID != target {
                reason = "device \(tap.playingToUID ?? "none") → \(target ?? "none")"
            } else if let target, let device = AudioObjectID.device(withUID: target) {
                let drift = ProcessTap.needsTapDriftCompensation(
                    tapRate: tap.tapSampleRate, outputRate: device.nominalSampleRate ?? 0,
                    outputIsBluetooth: device.isBluetoothDevice, outputIsDefault: target == defaultUID
                )
                if drift != tap.driftCompensation { reason = "drift compensation \(drift)" }
            }
            if reason == nil, errors[id] != nil { reason = "retry after error" }
            if let reason {
                logger.notice("Rebuilding tap for \(app.name, privacy: .private): \(reason, privacy: .private)")
                applyTap(for: app)
            }
        }
        // Playing apps with saved settings whose first tap failed.
        for app in latestApps.values where taps[app.id] == nil && shouldTapOnItsOwn(app) {
            applyTap(for: app)
        }
    }

    /// After sleep the HAL may have reset devices; rebuild every tap.
    func rebuildAll() {
        for (id, app) in tappedApps where taps[id] != nil {
            applyTap(for: latestApps[id] ?? app)
        }
    }

    /// Releases taps of apps that quit while not in the playing list (paused, then quit).
    func pruneQuitApps() {
        for id in Array(taps.keys) {
            if let pid = knownPIDs[id], kill(pid, 0) != 0, errno == ESRCH {
                removeTap(for: id)
                // Until the app list catches up, don't let reconcile re-tap the quit app.
                latestApps[id] = nil
            }
        }
    }

    /// The device a tap should play to: the chosen device if connected, else the default.
    nonisolated static func routeTarget(chosen: String?, isConnected: (String) -> Bool, defaultUID: String?) -> String? {
        if let chosen, isConnected(chosen) { return chosen }
        return defaultUID
    }

    private static func defaultOutputUID() -> String? {
        (try? AudioObjectID.defaultOutputDevice()).flatMap { try? $0.deviceUID() }
    }

    /// Logs taps whose input delivered fewer frames than the output needed (partial
    /// deliveries; it does not prove resampling works). Called from a slow main-thread timer.
    func logShortBuffers() {
        for (id, tap) in taps where tap.shortBufferCount > reportedShortBuffers[id, default: 0] {
            reportedShortBuffers[id] = tap.shortBufferCount
            logger.notice("Tap \(id, privacy: .private): \(tap.shortBufferCount) IO cycles with fewer tap frames than output frames")
        }
    }

    /// Without the permission a tap delivers silence while still muting the app, so saved
    /// settings would silence it. Disallowing releases every tap (settings are kept) and stops
    /// new ones; allowing again re-taps the playing apps that have settings.
    ///
    /// `restoreSaved` false (permission unreadable) still lets the user change an app, which is
    /// also what makes macOS ask for the permission, but saved settings are not applied to apps
    /// the user has not touched in this run: if access is in fact denied, Mixr would otherwise
    /// silence those apps at launch with nothing on screen saying why.
    func setTapsAllowed(_ allowed: Bool, restoreSaved: Bool = true) {
        guard allowed != tapsAllowed || restoreSaved != restoresSavedSettings else { return }
        tapsAllowed = allowed
        restoresSavedSettings = restoreSaved
        logger.notice("Taps \(allowed ? "allowed" : "not allowed", privacy: .public), saved settings \(restoreSaved ? "applied" : "only for changed apps", privacy: .public)")
        if allowed { reconcile() } else { stopAll() }
    }

    /// Whether an app with no tap should get one without a user action (app list changes,
    /// reconcile): it has non-default settings, and saved settings may be applied or the user
    /// changed this app since launch.
    private func shouldTapOnItsOwn(_ app: AudioApp) -> Bool {
        Self.shouldTapOnItsOwn(
            setting: setting(for: app), restoreSaved: restoresSavedSettings, changedThisRun: changedThisRun.contains(app.id)
        )
    }

    /// True when the app has a saved setting that is not applied because the permission cannot
    /// be read and the user has not changed this app yet (the app plays at its own level).
    func isSavedSettingPending(for app: AudioApp) -> Bool {
        taps[app.id] == nil && !setting(for: app).isDefault && !shouldTapOnItsOwn(app)
    }

    nonisolated static func shouldTapOnItsOwn(setting: AppVolume, restoreSaved: Bool, changedThisRun: Bool) -> Bool {
        !setting.isDefault && (restoreSaved || changedThisRun)
    }

    func stopAll() {
        for id in Array(taps.keys) { removeTap(for: id) }
    }

    private func update(_ value: AppVolume, for app: AudioApp) {
        changedThisRun.insert(app.id)
        settings[app.id] = value
        store.save(settings)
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
        guard tapsAllowed else { return false }
        let value = setting(for: app)
        // A disconnected chosen device falls back to the system output (nil).
        let connected = value.outputUID.flatMap { AudioObjectID.device(withUID: $0) != nil ? $0 : nil }
        let tap = ProcessTap(processObjectIDs: app.processObjectIDs, outputUID: connected, gain: value.effectiveGain)
        do {
            try tap.start(name: app.name)
            taps.updateValue(tap, forKey: app.id)?.stop()
            tappedApps[app.id] = app
            // Every live tap needs its PID for quit detection; removeTap clears it, and a re-tap
            // from reconcile (e.g. after the permission comes back) does not pass appsChanged.
            knownPIDs[app.id] = app.pid
            errors[app.id] = nil
            logger.notice("Tapping \(app.name, privacy: .private) (\(app.processObjectIDs.count) process objects)")
            return true
        } catch {
            errors[app.id] = String(describing: error)
            logger.error("Tap for \(app.name, privacy: .private) failed: \(String(describing: error), privacy: .private)")
            return false
        }
    }

    private func removeTap(for id: String) {
        taps.removeValue(forKey: id)?.stop()
        reportedShortBuffers[id] = nil
        tappedApps[id] = nil
        knownPIDs[id] = nil
        errors[id] = nil
    }
}
