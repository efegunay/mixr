import AppKit
import CoreAudio
import Observation
import os

/// One app in the menu: a user-facing app plus every Core Audio process object (helpers
/// included) that currently plays audio for it.
struct AudioApp: Identifiable, Equatable {
    /// Bundle ID when known, otherwise the resolved PID. Stable while the app keeps running.
    let id: String
    let pid: pid_t
    let bundleID: String?
    let name: String
    let bundleURL: URL?
    let processObjectIDs: [AudioObjectID]
}

/// Keeps `apps` equal to the set of apps whose processes are running audio output right now.
///
/// Listens (on the main queue) to `kAudioHardwarePropertyProcessObjectList` on the system
/// object and to `kAudioProcessPropertyIsRunningOutput` on each process object, both from
/// AudioHardware.h. Every change schedules one coalesced refresh.
@MainActor
@Observable
final class AudioAppMonitor {
    private(set) var apps: [AudioApp] = []
    /// Called on the main thread after `apps` changes.
    @ObservationIgnored var onAppsChanged: (([AudioApp]) -> Void)?

    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "AudioAppMonitor")
    @ObservationIgnored private var processListListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var safetyTimer: Timer?
    @ObservationIgnored private let ownPID = ProcessInfo.processInfo.processIdentifier

    func start() {
        guard processListListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleRefresh(reason: "process list changed") }
        }
        var address = AudioObjectID.address(kAudioHardwarePropertyProcessObjectList)
        let status = AudioObjectAddPropertyListenerBlock(.system, &address, .main, listener)
        if status == noErr {
            processListListener = listener
        } else {
            logger.error("Process list listener failed: \(status)")
        }
        refresh()
        startSafetyRefresh()
    }

    /// Safety net: re-reads the process list every few seconds in case a HAL notification is
    /// missed. Logs when it finds a change the listeners did not report, so that case is visible.
    private func startSafetyRefresh() {
        safetyTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // A listener-triggered refresh is already on its way; let it report the change.
                guard let self, !self.refreshScheduled else { return }
                let before = self.apps
                self.refresh()
                if self.apps != before {
                    self.logger.notice("Safety refresh found a change the listeners missed")
                }
            }
        }
        safetyTimer?.tolerance = 0.5
    }

    func stop() {
        safetyTimer?.invalidate()
        safetyTimer = nil
        if let listener = processListListener {
            var address = AudioObjectID.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(.system, &address, .main, listener)
            processListListener = nil
        }
        for objectID in Array(processListeners.keys) { removeListener(from: objectID) }
    }

    private func scheduleRefresh(reason: String) {
        logger.debug("HAL notification: \(reason, privacy: .public)")
        guard !refreshScheduled else { return }
        refreshScheduled = true
        // Short delay so a burst of HAL notifications (helpers starting together) is one refresh.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshScheduled = false
                self.refresh()
            }
        }
    }

    private func refresh() {
        let objectIDs: [AudioObjectID]
        do {
            objectIDs = try AudioObjectID.readProcessObjectList()
        } catch {
            logger.error("Reading process list failed: \(String(describing: error))")
            return
        }
        syncListeners(with: objectIDs)

        var grouped: [String: AudioApp] = [:]
        var order: [String] = []
        for objectID in objectIDs {
            guard let pid = objectID.processPID, pid != ownPID, objectID.processIsRunningOutput else { continue }
            let coreAudioBundleID = objectID.processBundleID
            guard let resolved = AppResolver.resolve(pid: pid, coreAudioBundleID: coreAudioBundleID) else {
                logger.debug("No app found for audio process \(pid) (\(coreAudioBundleID ?? "no bundle ID", privacy: .private))")
                continue
            }
            guard resolved.pid != ownPID else { continue }

            let key = resolved.bundleID ?? "pid:\(resolved.pid)"
            if let existing = grouped[key] {
                grouped[key] = AudioApp(
                    id: existing.id, pid: existing.pid, bundleID: existing.bundleID, name: existing.name,
                    bundleURL: existing.bundleURL, processObjectIDs: existing.processObjectIDs + [objectID]
                )
            } else {
                order.append(key)
                grouped[key] = AudioApp(
                    id: key, pid: resolved.pid, bundleID: resolved.bundleID, name: resolved.name,
                    bundleURL: resolved.bundleURL, processObjectIDs: [objectID]
                )
            }
        }

        let newApps = order.compactMap { grouped[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if newApps != apps {
            let names = newApps.map(\.name).joined(separator: ", ")
            logger.notice("Apps playing audio: [\(names, privacy: .private)]")
            apps = newApps
            onAppsChanged?(newApps)
        }
    }

    private func syncListeners(with objectIDs: [AudioObjectID]) {
        let current = Set(objectIDs)
        for objectID in processListeners.keys where !current.contains(objectID) {
            removeListener(from: objectID)
        }
        for objectID in current where processListeners[objectID] == nil {
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, addresses in
                let selector = addresses.pointee.mSelector.fourCC
                MainActor.assumeIsolated {
                    self?.scheduleRefresh(reason: "\(selector) of process object \(objectID) changed")
                }
            }
            // On Efe's Mac no IsRunningOutput notification ever arrived, so also listen to
            // IsRunning; the logs show which one (if any) the HAL actually sends.
            var added = false
            for selector in Self.processSelectors {
                var address = AudioObjectID.address(selector)
                if AudioObjectAddPropertyListenerBlock(objectID, &address, .main, listener) == noErr { added = true }
            }
            if added { processListeners[objectID] = listener }
        }
    }

    private func removeListener(from objectID: AudioObjectID) {
        guard let listener = processListeners.removeValue(forKey: objectID) else { return }
        for selector in Self.processSelectors {
            var address = AudioObjectID.address(selector)
            // Fails harmlessly if the process object is already gone.
            AudioObjectRemovePropertyListenerBlock(objectID, &address, .main, listener)
        }
    }

    private static let processSelectors = [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunning]
}
