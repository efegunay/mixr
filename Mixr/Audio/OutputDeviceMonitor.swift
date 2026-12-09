import CoreAudio
import Observation
import os

struct OutputDevice: Identifiable, Equatable {
    var id: String { uid }
    let uid: String
    let name: String
}

/// Live list of output devices and the current system default output.
///
/// Listens to `kAudioHardwarePropertyDevices` and `kAudioHardwarePropertyDefaultOutputDevice` on
/// the system object (system-object notifications do arrive on Efe's Mac; process-object ones
/// did not), with a slow safety refresh like `AudioAppMonitor`.
@MainActor
@Observable
final class OutputDeviceMonitor {
    private(set) var devices: [OutputDevice] = []
    private(set) var defaultDevice: OutputDevice?
    /// Called on the main thread when the device list or the default output changes.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "OutputDeviceMonitor")
    private static let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]

    func start() {
        guard listener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        for selector in Self.selectors {
            var address = AudioObjectID.address(selector)
            let status = AudioObjectAddPropertyListenerBlock(.system, &address, .main, listener)
            if status != noErr { logger.error("Listener for \(selector.fourCC, privacy: .public) failed: \(status)") }
        }
        self.listener = listener
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        let ids = (try? AudioObjectID.allDevices()) ?? []
        var list: [OutputDevice] = []
        // Aggregate devices are left out: an aggregate cannot be a sub-device of Mixr's own
        // aggregate (FineTune works around this by flattening; not needed for milestone 3).
        for id in ids where id.outputStreamCount > 0 && !id.isAggregateDevice {
            guard let uid = try? id.deviceUID(), !uid.hasPrefix(ProcessTap.aggregateUIDPrefix) else { continue }
            list.append(OutputDevice(uid: uid, name: id.name ?? uid))
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let defaultUID = (try? AudioObjectID.defaultOutputDevice()).flatMap { try? $0.deviceUID() }
        let newDefault = list.first { $0.uid == defaultUID }
        guard list != devices || newDefault != defaultDevice else { return }
        logger.notice("Outputs: [\(list.map(\.name).joined(separator: ", "), privacy: .private)], default \(newDefault?.name ?? "none", privacy: .private)")
        if list != devices { devices = list }
        if newDefault != defaultDevice { defaultDevice = newDefault }
        onChange?()
    }

    /// Makes the device with this UID the system output. Apps that follow the system output
    /// move with it through the usual `onChange` -> reconcile path.
    func setDefaultDevice(uid: String) {
        guard uid != defaultDevice?.uid, let device = AudioObjectID.device(withUID: uid) else { return }
        do {
            try AudioObjectID.setDefaultOutputDevice(device)
        } catch {
            logger.error("\(String(describing: error), privacy: .public)")
        }
        refresh()
    }
}
