import SwiftUI

/// The menu bar window, laid out like a Control Center module: a bold header, an optional
/// permission card, the app list (scrolls once it is taller than `maxListHeight`) and a
/// menu-style footer.
struct MenuContentView: View {
    let model: AppModel
    /// "Check for Updates…" (Sparkle, MixrApp.swift); nil hides the row.
    var checkForUpdates: (() -> Void)?

    /// About six app rows; past this the list scrolls instead of growing off screen.
    private let maxListHeight: CGFloat = 372
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, MenuMetrics.outerPadding)
                .padding(.top, 12)
                .padding(.bottom, 8)

            PermissionBanner(permission: model.permission)
                .padding(.horizontal, MenuMetrics.outerPadding)
                .padding(.bottom, 8)

            OutputVolumeSection(output: model.outputVolume, outputs: model.outputs)
                .padding(.horizontal, MenuMetrics.innerPadding)

            Divider()
                .padding(.horizontal, MenuMetrics.outerPadding)
                .padding(.vertical, 6)

            if model.monitor.apps.isEmpty {
                EmptyAppsView()
                    .padding(.horizontal, MenuMetrics.outerPadding)
            } else {
                SectionLabel("Apps")
                    .padding(.horizontal, MenuMetrics.outerPadding)
                    .padding(.bottom, 2)
                appList
            }

            Divider()
                .padding(.horizontal, MenuMetrics.outerPadding)
                .padding(.vertical, 6)

            if let checkForUpdates {
                MenuItemButton(title: "Check for Updates…", action: checkForUpdates)
                    .padding(.horizontal, MenuMetrics.innerPadding)
            }
            MenuItemButton(title: "Quit Mixr", shortcut: "⌘Q") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
            .padding(.horizontal, MenuMetrics.innerPadding)
            .padding(.bottom, 6)
        }
        .frame(width: 340)
        .onAppear {
            model.permission.refresh()
            model.outputVolume.refresh()
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Mixr")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !model.monitor.apps.isEmpty {
                Text(model.monitor.apps.count == 1 ? "1 app" : "\(model.monitor.apps.count) apps")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var appList: some View {
        ScrollView(.vertical) {
            VStack(spacing: 2) {
                ForEach(model.monitor.apps) { app in
                    AppRow(
                        app: app,
                        volumes: model.volumes,
                        outputs: model.outputs,
                        canControl: model.permission.state.allowsTaps
                    )
                }
            }
            .padding(.horizontal, MenuMetrics.innerPadding)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                listHeight = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(listHeight > maxListHeight ? .automatic : .never)
        .frame(height: min(listHeight, maxListHeight))
    }
}

/// Shared spacing, so the header, rows and footer line up.
enum MenuMetrics {
    /// Text and controls inset from the window edge.
    static let outerPadding: CGFloat = 14
    /// Rows with a hover highlight sit closer to the edge; their own padding makes up the rest.
    static let innerPadding: CGFloat = 6
    static let cornerRadius: CGFloat = 8
    static var rowPadding: CGFloat { outerPadding - innerPadding }
}

/// Small grey heading, like "Output" in Control Center's Sound module.
struct SectionLabel: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

struct EmptyAppsView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "speaker.zzz")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.tertiary)
            Text("No Apps Playing Audio")
                .font(.system(size: 13, weight: .medium))
            Text("Apps appear here while they play sound.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .accessibilityElement(children: .combine)
    }
}

/// A full-width row that looks like a menu item: highlighted on hover, shortcut on the right.
struct MenuItemButton: View {
    let title: String
    var shortcut: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, MenuMetrics.rowPadding)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverHighlightButtonStyle())
    }
}

/// Menu-item look: a rounded highlight under the pointer, a slightly stronger one while pressed.
struct HoverHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverHighlight(isPressed: configuration.isPressed) {
            configuration.label
        }
    }
}

struct HoverHighlight<Content: View>: View {
    let isPressed: Bool
    let content: Content
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    init(isPressed: Bool = false, @ViewBuilder content: () -> Content) {
        self.isPressed = isPressed
        self.content = content()
    }

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: MenuMetrics.cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(highlightOpacity))
            )
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }

    private var highlightOpacity: Double {
        guard isEnabled else { return 0 }
        if isPressed { return 0.12 }
        return isHovering ? 0.07 : 0
    }
}
