import Foundation
import Testing
@testable import MoePeek

@MainActor
@Suite struct SettingsNavigationTests {
    @Test func settingsTabIncludesSidebarDestinationsAndRejectsRemovedOrderTab() {
        #expect(SettingsTab.allCases == [.general, .shortcuts, .services, .audio, .excludedApps, .about])
        #expect(SettingsTab(rawValue: "providerOrder") == nil)
        #expect(SettingsTab(rawValue: "shortcuts") == .shortcuts)
    }

    @Test func reorderingEnabledProvidersUpdatesOrderList() {
        let initial = ["apple", "google", "deepl"]

        let movedFirstToEnd = ServiceSettingsView.reorderedProviderIDs(
            currentOrderedIDs: initial,
            from: IndexSet(integer: 0),
            to: 3
        )
        #expect(movedFirstToEnd == ["google", "deepl", "apple"])

        let movedLastToFront = ServiceSettingsView.reorderedProviderIDs(
            currentOrderedIDs: initial,
            from: IndexSet(integer: 2),
            to: 0
        )
        #expect(movedLastToFront == ["deepl", "apple", "google"])
    }

    @Test func togglingProviderUpdatesOrderWithoutDuplicates() {
        let appended = ServiceSettingsView.updatedProviderOrder(
            ["google"],
            providerID: "deepl",
            isEnabled: true
        )
        #expect(appended == ["google", "deepl"])

        let deduplicated = ServiceSettingsView.updatedProviderOrder(
            appended,
            providerID: "deepl",
            isEnabled: true
        )
        #expect(deduplicated == ["google", "deepl"])

        let removed = ServiceSettingsView.updatedProviderOrder(
            deduplicated,
            providerID: "google",
            isEnabled: false
        )
        #expect(removed == ["deepl"])
    }
}
