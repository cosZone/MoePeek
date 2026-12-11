import AppKit
import Defaults
import SwiftUI

/// Manages the Settings window lifecycle using AppKit NSWindow + NSHostingView,
/// avoiding SwiftUI's Settings scene which resets activation policy to .regular
/// on launch and causes the dock icon to appear despite LSUIElement=YES.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let registry: TranslationProviderRegistry
    private let ttsRegistry: TTSProviderRegistry
    private let ttsCoordinator: TTSCoordinator
    private let updaterController: UpdaterController?

    init(
        registry: TranslationProviderRegistry,
        ttsRegistry: TTSProviderRegistry,
        ttsCoordinator: TTSCoordinator,
        updaterController: UpdaterController?
    ) {
        self.registry = registry
        self.ttsRegistry = ttsRegistry
        self.ttsCoordinator = ttsCoordinator
        self.updaterController = updaterController
    }

    static let defaultSize = NSSize(width: 720, height: 640)
    static let minimumSize = NSSize(width: 720, height: 420)
    static let windowStyleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    static func initialWindowSize(for visibleFrame: NSRect?) -> NSSize {
        guard let visibleFrame else { return defaultSize }
        let maxHeight = max(minimumSize.height, visibleFrame.height - 64)
        return NSSize(
            width: min(defaultSize.width, max(minimumSize.width, visibleFrame.width - 40)),
            height: min(defaultSize.height, maxHeight)
        )
    }

    func showWindow() {
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let settingsView = SettingsView(
            registry: registry,
            ttsRegistry: ttsRegistry,
            ttsCoordinator: ttsCoordinator,
            updaterController: updaterController
        )
        let hostingView = NSHostingView(rootView: settingsView)
        let initialSize = Self.initialWindowSize(for: NSScreen.main?.visibleFrame)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: Self.windowStyleMask,
            backing: .buffered,
            defer: false
        )
        window.title = "MoePeek \(String(localized: "Settings"))"
        window.contentView = hostingView
        window.contentMinSize = Self.minimumSize
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - NSWindowDelegate

    nonisolated func windowWillClose(_: Notification) {
        MainActor.assumeIsolated {
            self.window?.contentView = nil
            self.window = nil
            if !Defaults[.showInDock] {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
