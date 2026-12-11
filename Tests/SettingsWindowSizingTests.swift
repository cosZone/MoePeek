import AppKit
import Testing
@testable import MoePeek

@MainActor
@Suite struct SettingsWindowSizingTests {
    @Test func settingsWindowStyleAllowsResizingAndMinimizing() {
        #expect(SettingsWindowController.windowStyleMask.contains(.resizable))
        #expect(SettingsWindowController.windowStyleMask.contains(.miniaturizable))
        #expect(SettingsWindowController.windowStyleMask.contains(.titled))
        #expect(SettingsWindowController.windowStyleMask.contains(.closable))
    }

    @Test func initialWindowSizeFitsSmallScreensWithoutExceedingVisibleHeight() {
        let smallScreen = NSRect(x: 0, y: 0, width: 1280, height: 640)
        let size = SettingsWindowController.initialWindowSize(for: smallScreen)

        #expect(size.width == SettingsWindowController.defaultSize.width)
        #expect(size.height == 576)
        #expect(size.height >= SettingsWindowController.minimumSize.height)
    }

    @Test func initialWindowSizeUsesDefaultOnLargeScreens() {
        let largeScreen = NSRect(x: 0, y: 0, width: 2560, height: 1400)
        let size = SettingsWindowController.initialWindowSize(for: largeScreen)

        #expect(size == SettingsWindowController.defaultSize)
    }

    @Test func initialWindowSizeRespectsMinimumHeightOnVeryShortFrames() {
        let shortScreen = NSRect(x: 0, y: 0, width: 1024, height: 420)
        let size = SettingsWindowController.initialWindowSize(for: shortScreen)

        #expect(size.height == SettingsWindowController.minimumSize.height)
    }
}
