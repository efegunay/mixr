import SwiftUI

/// One app: icon, name and output device on top, mute button, volume slider and percentage below.
struct AppRow: View {
    let app: AudioApp
    let volumes: VolumeController
    let outputs: OutputDeviceMonitor
    let canControl: Bool

    var body: some View {
        let setting = volumes.setting(for: app)
        HoverHighlight {
            HStack(alignment: .top, spacing: 10) {
                AppIcon(app: app)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        OutputMenu(app: app, setting: setting, volumes: volumes, outputs: outputs)
                    }

                    VolumeControl(app: app, setting: setting, volumes: volumes)

                    if volumes.isSavedSettingPending(for: app) {
                        RowNote(
                            symbol: "info.circle",
                            text: "Saved setting not applied: playing at 100%. Change it here to apply it.",
                            tint: .secondary
                        )
                    }
                    if let error = volumes.errors[app.id] {
                        RowNote(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange)
                    }
                }
            }
            .padding(.horizontal, MenuMetrics.rowPadding)
            .padding(.vertical, 6)
        }
        // Outside HoverHighlight, so a row without permission also gets no hover highlight.
        .disabled(!canControl)
        .help(canControl ? (app.bundleID ?? app.name) : "Allow System Audio Recording to change this app's volume.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.name)
    }
}

/// The app's own icon, or a generic app symbol for helpers without a bundle.
struct AppIcon: View {
    let app: AudioApp

    var body: some View {
        Group {
            if let url = app.bundleURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "app.dashed")
                    .resizable()
                    .fontWeight(.light)
                    .foregroundStyle(.secondary)
                    .padding(3)
            }
        }
        .aspectRatio(contentMode: .fit)
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

struct VolumeControl: View {
    let app: AudioApp
    let setting: AppVolume
    let volumes: VolumeController

    var body: some View {
        let percent = AppRowText.percent(setting.volume)
        HStack(spacing: 6) {
            Button {
                volumes.toggleMute(for: app)
            } label: {
                Image(
                    systemName: AppRowText.volumeSymbol(volume: setting.volume, isMuted: setting.isMuted),
                    variableValue: setting.isMuted ? nil : Double(setting.volume)
                )
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(setting.isMuted ? Color.secondary : Color.primary)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(setting.isMuted ? "Unmute" : "Mute")
            .accessibilityLabel(setting.isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")

            Slider(
                value: Binding(
                    get: { Double(setting.volume) },
                    set: { volumes.setVolume(Float32($0), for: app) }
                ),
                in: 0...1
            )
            .controlSize(.small)
            .tint(setting.isMuted ? Color.secondary : Color.accentColor)
            .accessibilityLabel("Volume for \(app.name)")
            .accessibilityValue(setting.isMuted ? "\(percent), muted" : percent)

            Text(percent)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

/// Compact output device menu: shows the chosen device's name, lists all outputs with a checkmark.
struct OutputMenu: View {
    let app: AudioApp
    let setting: AppVolume
    let volumes: VolumeController
    let outputs: OutputDeviceMonitor

    var body: some View {
        let selected = setting.outputUID
        let connected = outputs.devices.map(\.uid)
        let isDisconnected = AppRowText.isDisconnected(selectedUID: selected, connectedUIDs: connected)
        let title = AppRowText.outputTitle(
            selectedUID: selected,
            devices: outputs.devices,
            savedName: setting.outputName
        )

        Menu {
            Picker(
                "Output",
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
                if let selected, isDisconnected {
                    Text("\(setting.outputName ?? "Device") (disconnected, using System Output)").tag(selected)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 3) {
                if isDisconnected {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 140, alignment: .trailing)
        .help(isDisconnected
              ? "\(title): device is disconnected, playing on System Output"
              : "Output device for \(app.name)")
        .accessibilityLabel("Output device for \(app.name)")
        .accessibilityValue(title)
    }

    private var defaultLabel: String {
        if let name = outputs.defaultDevice?.name { return "System Output (\(name))" }
        return "System Output"
    }
}

/// Small caption under a row for a pending saved setting or a tap error.
struct RowNote: View {
    let symbol: String
    let text: String
    let tint: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11))
        .padding(.top, 1)
    }
}

/// Text and symbol choices for a row, kept free of SwiftUI so they can be unit tested.
enum AppRowText {
    /// "0%" ... "100%", rounded; values outside 0...1 or not a number use `AppVolume`'s clamp.
    static func percent(_ volume: Float32) -> String {
        "\(Int((AppVolume.clampedVolume(volume) * 100).rounded()))%"
    }

    /// SF Symbol for the mute button. Non-muted symbols take a variable value (the volume) for
    /// their waves, like the system Sound menu.
    static func volumeSymbol(volume: Float32, isMuted: Bool) -> String {
        if isMuted { return "speaker.slash.fill" }
        return AppVolume.clampedVolume(volume) <= 0 ? "speaker.fill" : "speaker.wave.3.fill"
    }

    /// True when the app was sent to a device that is not connected right now.
    static func isDisconnected(selectedUID: String?, connectedUIDs: [String]) -> Bool {
        guard let selectedUID else { return false }
        return !connectedUIDs.contains(selectedUID)
    }

    /// Short name for the output menu's label.
    static func outputTitle(selectedUID: String?, devices: [OutputDevice], savedName: String?) -> String {
        guard let selectedUID else { return "System Output" }
        if let device = devices.first(where: { $0.uid == selectedUID }) { return device.name }
        return savedName ?? "Device"
    }
}
