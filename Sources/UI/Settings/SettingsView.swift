import Defaults
import SwiftUI

/// Root Settings view using a fixed macOS sidebar navigation layout.
///
/// Uses an explicit two-column `HStack` + sidebar `List` instead of `TabView`
/// or `NavigationSplitView` so the AppKit-hosted `NSWindow` never injects a
/// collapsible toolbar `Navigation Tab Bar` that overflows into `>>` on macOS 26.
struct SettingsView: View {
    let registry: TranslationProviderRegistry
    let ttsRegistry: TTSProviderRegistry
    let ttsCoordinator: TTSCoordinator
    let updaterController: UpdaterController?

    @Default(.selectedSettingsTab) private var selectedTab
    @Default(.enabledProviders) private var enabledProviders

    private static let sidebarWidth: CGFloat = 196

    /// Bridges non-optional `Defaults` tab storage to macOS `List(selection:)`
    /// while ignoring deselection so a settings pane is always active.
    private var sidebarSelection: Binding<SettingsTab?> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if let newValue {
                    selectedTab = newValue
                }
            }
        )
    }

    private var enabledProviderCount: Int {
        registry.providers.reduce(into: 0) { count, provider in
            if enabledProviders.contains(provider.id) {
                count += 1
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)

            Divider()

            detailView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            minWidth: SettingsWindowController.minimumSize.width,
            maxWidth: .infinity,
            minHeight: SettingsWindowController.minimumSize.height,
            maxHeight: .infinity
        )
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section("Core") {
                sidebarRow(.general, title: "General", systemImage: "gearshape")
                sidebarRow(.shortcuts, title: "Shortcuts", systemImage: "command")
                sidebarRow(
                    .services,
                    title: "Services",
                    systemImage: "globe",
                    badgeCount: enabledProviderCount
                )
            }

            Section("Behavior") {
                sidebarRow(.audio, title: "Audio", systemImage: "speaker.wave.2")
                sidebarRow(.excludedApps, title: "Excluded Apps", systemImage: "xmark.app")
            }

            Section {
                sidebarRow(.about, title: "About", systemImage: "info.circle")
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func sidebarRow(
        _ tab: SettingsTab,
        title: LocalizedStringKey,
        systemImage: String,
        badgeCount: Int? = nil
    ) -> some View {
        HStack(spacing: 6) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let badgeCount, badgeCount > 0 {
                Text("\(badgeCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.secondary.opacity(0.16)))
            }
        }
        .tag(tab)
    }

    // MARK: - Detail Content

    @ViewBuilder
    private var detailView: some View {
        switch selectedTab {
        case .general:
            GeneralSettingsView()
        case .shortcuts:
            ShortcutsSettingsView()
        case .services:
            ServiceSettingsView(registry: registry)
        case .audio:
            TTSSettingsView(
                registry: ttsRegistry,
                translationRegistry: registry,
                coordinator: ttsCoordinator
            )
        case .excludedApps:
            ExcludedAppsSettingsView()
        case .about:
            AboutSettingsView(updaterController: updaterController)
        }
    }
}
