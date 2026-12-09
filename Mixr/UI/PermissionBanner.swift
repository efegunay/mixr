import SwiftUI

/// Card shown above the app list while Mixr cannot (or may not) tap apps.
struct PermissionBanner: View {
    let permission: AudioCapturePermission

    var body: some View {
        switch permission.state {
        case .granted:
            EmptyView()
        case .notDetermined:
            banner(
                symbol: "waveform.badge.exclamationmark",
                title: "Allow System Audio Recording",
                text: "Mixr needs this permission to change each app's volume.",
                button: permission.isRequesting ? "Waiting…" : "Allow Access",
                action: permission.request
            )
        case .denied:
            banner(
                symbol: "xmark.octagon.fill",
                title: "System Audio Recording Is Off",
                text: "Turn it on in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen this menu.",
                button: "Open System Settings",
                action: permission.openSystemSettings
            )
        case .unknown:
            banner(
                symbol: "questionmark.circle.fill",
                title: "Permission Unknown",
                text: "Mixr can't read the System Audio Recording permission. Check that Mixr is allowed in System Settings → Privacy & Security → Screen & System Audio Recording. Until then, saved settings apply only to apps you change here.",
                button: "Open System Settings",
                action: permission.openSystemSettings
            )
        }
    }

    private func banner(symbol: String, title: String, text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(button, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(permission.state == .notDetermined && permission.isRequesting)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary.opacity(0.6))
        )
        .accessibilityElement(children: .contain)
    }
}
