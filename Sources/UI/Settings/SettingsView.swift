import Defaults
import SwiftUI

struct SettingsView: View {
    let registry: TranslationProviderRegistry
    let ttsRegistry: TTSProviderRegistry
    let ttsCoordinator: TTSCoordinator
    let updaterController: UpdaterController?

    @Default(.selectedSettingsTab) private var selectedTab

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView()
                .tabItem {
                    Label("General", systemImage: "gear")
                }
                .tag(SettingsTab.general)

            ExcludedAppsSettingsView()
                .tabItem {
                    Label("Excluded Apps", systemImage: "xmark.app")
                }
                .tag(SettingsTab.excludedApps)

            ServiceSettingsView(registry: registry)
                .tabItem {
                    Label("Services", systemImage: "globe")
                }
                .tag(SettingsTab.services)

            ProviderOrderSettingsView(registry: registry)
                .tabItem {
                    Label("Order", systemImage: "list.number")
                }
                .tag(SettingsTab.providerOrder)

            TTSSettingsView(registry: ttsRegistry, translationRegistry: registry, coordinator: ttsCoordinator)
                .tabItem {
                    Label("Audio", systemImage: "speaker.wave.2")
                }
                .tag(SettingsTab.audio)

            AboutSettingsView(updaterController: updaterController)
                .tabItem {
                    Label("About", systemImage: "info.circle")
                }
                .tag(SettingsTab.about)
        }
        .frame(
            minWidth: SettingsWindowController.minimumSize.width,
            maxWidth: .infinity,
            minHeight: SettingsWindowController.minimumSize.height,
            maxHeight: .infinity
        )
    }
}
