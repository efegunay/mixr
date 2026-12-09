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
                        AppRow(app: app)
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

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 20, height: 20)
            Text(app.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
        }
        .help(app.bundleID ?? app.name)
    }

    private var icon: NSImage {
        if let url = app.bundleURL {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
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
                text: "Mixr can't read the System Audio Recording permission. Check that Mixr is allowed in System Settings → Privacy & Security → Screen & System Audio Recording.",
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
