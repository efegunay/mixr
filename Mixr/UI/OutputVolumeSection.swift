import SwiftUI

/// Volume of the current output device as a whole (e.g. AirPods), like the slider in the
/// system Sound menu. Laid out like an app row so the sliders line up.
struct OutputVolumeSection: View {
    let output: OutputVolumeController
    let outputs: OutputDeviceMonitor

    var body: some View {
        let volume = output.volume ?? 0
        let percent = AppRowText.percent(volume)
        let deviceName = output.deviceName ?? "No Output Device"

        VStack(alignment: .leading, spacing: 4) {
            SectionLabel("Sound Output")
                .padding(.horizontal, MenuMetrics.rowPadding)

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: output.isBluetooth ? "headphones" : "hifispeaker.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.accentColor))
                    .frame(width: 28, height: 28)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    DefaultOutputMenu(outputs: outputs, title: deviceName)

                    HStack(spacing: 6) {
                        Button(action: output.toggleMute) {
                            Image(
                                systemName: AppRowText.volumeSymbol(volume: volume, isMuted: output.isMuted),
                                variableValue: output.isMuted ? nil : Double(volume)
                            )
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(output.isMuted ? Color.secondary : Color.primary)
                            .frame(width: 20, height: 18)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .disabled(!output.canMute)
                        .help(output.isMuted ? "Unmute" : "Mute")
                        .accessibilityLabel(output.isMuted ? "Unmute \(deviceName)" : "Mute \(deviceName)")

                        Slider(
                            value: Binding(
                                get: { Double(volume) },
                                set: { output.setVolume(Float32($0)) }
                            ),
                            in: 0...1
                        )
                        .controlSize(.small)
                        .tint(output.isMuted ? Color.secondary : Color.accentColor)
                        .disabled(!output.canSetVolume)
                        .accessibilityLabel("Output volume for \(deviceName)")
                        .accessibilityValue(output.isMuted ? "\(percent), muted" : percent)

                        Text(output.volume == nil ? "–" : percent)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                            .accessibilityHidden(true)
                    }

                    if output.deviceName != nil && !output.canSetVolume {
                        RowNote(
                            symbol: "info.circle",
                            text: "This device's volume can't be changed from the Mac. Use its own controls.",
                            tint: .secondary
                        )
                    }
                }
            }
            .padding(.horizontal, MenuMetrics.rowPadding)
            .padding(.vertical, 6)

            if output.isBluetooth {
                // No public API for AirPods listening modes; send the user to System Settings,
                // where the device's own settings are.
                MenuItemButton(title: BluetoothSettings.buttonTitle(deviceName: output.deviceName)) {
                    BluetoothSettings.open()
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The output device's name as a menu, listing every output with a checkmark on the current one.
struct DefaultOutputMenu: View {
    let outputs: OutputDeviceMonitor
    let title: String

    var body: some View {
        Menu {
            Picker(
                "Sound Output",
                selection: Binding(
                    get: { outputs.defaultDevice?.uid ?? "" },
                    set: { outputs.setDefaultDevice(uid: $0) }
                )
            ) {
                ForEach(outputs.devices) { device in
                    Text(device.name).tag(device.uid)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize()
        .help("Choose the output device for all sound")
        .accessibilityLabel("Sound output device")
        .accessibilityValue(title)
    }
}

enum BluetoothSettings {
    static func buttonTitle(deviceName: String?) -> String {
        if let deviceName, deviceName.localizedCaseInsensitiveContains("AirPods") {
            return "AirPods Settings…"
        }
        return "Bluetooth Settings…"
    }

    /// Bluetooth pane of System Settings (macOS 13+ extension ID); the System Settings app if
    /// the URL does not open.
    static func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings"),
           NSWorkspace.shared.open(url) {
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}
