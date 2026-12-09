import SwiftUI

struct MenuContentView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mixr").font(.headline)

            PermissionBanner(permission: model.permission)

            Divider()

            if model.monitor.apps.isEmpty {
                Text("No apps are playing audio.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.monitor.apps) { app in
                        AppRow(app: app, volumes: model.volumes, outputs: model.outputs, canControl: model.permission.state.allowsTaps)
                    }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Quit Mixr") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { model.permission.refresh() }
    }
}

struct AppRow: View {
    let app: AudioApp
    let volumes: VolumeController
    let outputs: OutputDeviceMonitor
    let canControl: Bool

    var body: some View {
        let setting = volumes.setting(for: app)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(app.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Text("\(Int((setting.volume * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Button {
                    volumes.toggleMute(for: app)
                } label: {
                    Image(systemName: setting.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                .help(setting.isMuted ? "Unmute" : "Mute")

                Slider(
                    value: Binding(
                        get: { Double(setting.volume) },
                        set: { volumes.setVolume(Float32($0), for: app) }
                    ),
                    in: 0...1
                )
                .controlSize(.small)
            }
            .disabled(!canControl)
            OutputPicker(app: app, volumes: volumes, outputs: outputs)
                .disabled(!canControl)
            if volumes.isSavedSettingPending(for: app) {
                Text("Saved setting not applied: playing at 100%. Change it here to apply it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = volumes.errors[app.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .help(canControl ? (app.bundleID ?? app.name) : "Allow System Audio Recording to change this app's volume.")
    }

    private var icon: NSImage {
        if let url = app.bundleURL {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }
}

struct OutputPicker: View {
    let app: AudioApp
    let volumes: VolumeController
    let outputs: OutputDeviceMonitor

    var body: some View {
        let setting = volumes.setting(for: app)
        let selected = setting.outputUID
        Picker(
            selection: Binding(
                get: { selected ?? "" },
                set: { uid in
                    let name = outputs.devices.first { $0.uid == uid }?.name
                    volumes.setOutput(uid.isEmpty ? nil : uid, name: name, for: app)
                }
            )
        ) {
            Text(defaultLabel).tag("")
            Divider()
            ForEach(outputs.devices) { device in
                Text(device.name).tag(device.uid)
            }
            if let selected, !outputs.devices.contains(where: { $0.uid == selected }) {
                Text("\(setting.outputName ?? "Device") (disconnected, using System Output)").tag(selected)
            }
        } label: {
            Image(systemName: "hifispeaker")
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .help("Output device for \(app.name)")
    }

    private var defaultLabel: String {
        if let name = outputs.defaultDevice?.name { return "System Output (\(name))" }
        return "System Output"
    }
}

struct PermissionBanner: View {
    let permission: AudioCapturePermission

    var body: some View {
        switch permission.state {
        case .granted:
            EmptyView()
        case .notDetermined:
            banner(
                symbol: "waveform.badge.exclamationmark",
                text: "Mixr needs System Audio Recording permission to change each app's volume.",
                button: permission.isRequesting ? "Waiting…" : "Allow Access",
                action: permission.request
            )
        case .denied:
            banner(
                symbol: "xmark.octagon",
                text: "System Audio Recording is turned off for Mixr. Turn it on in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen this menu.",
                button: "Open System Settings",
                action: permission.openSystemSettings
            )
        case .unknown:
            banner(
                symbol: "questionmark.circle",
                text: "Mixr can't read the System Audio Recording permission. Check that Mixr is allowed in System Settings → Privacy & Security → Screen & System Audio Recording. Until then, saved settings apply only to apps you change here.",
                button: "Open System Settings",
                action: permission.openSystemSettings
            )
        }
    }

    private func banner(symbol: String, text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(.orange)
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
            Button(button, action: action)
                .disabled(permission.state == .notDetermined && permission.isRequesting)
        }
        .font(.callout)
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}
