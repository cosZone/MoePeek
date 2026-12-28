import AppKit
import Defaults
import os

/// Three-tier fallback strategy for grabbing selected text:
/// 1. Accessibility API (most apps)
/// 2. AppleScript (Safari-specific)
/// 3. Clipboard simulation (universal fallback)
enum TextSelectionManager {
    private static let log = Logger(subsystem: "com.nahida.MoePeek", category: "TextSelectionManager")

    /// Rich capture needs ⌘C simulation, which only the full detection mode permits.
    static var isRichCaptureEnabled: Bool {
        Defaults[.captureRichText] && Defaults[.textDetectionMode] == .full
    }

    @MainActor
    static func grabSelectedText() async -> String? {
        // Tier 1: Accessibility API
        if let text = AccessibilityGrabber.grabSelectedText() {
            log.debug("grabSelectedText resolved via accessibility")
            return text
        }

        // Tier 2: Safari AppleScript
        if let text = await AppleScriptGrabber.grabFromSafari() {
            log.debug("grabSelectedText resolved via safariAppleScript")
            return text
        }

        // Tier 3: Clipboard simulation
        if let text = await ClipboardGrabber.grabViaClipboard() {
            log.debug("grabSelectedText resolved via clipboard")
            return text
        }

        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        log.debug("grabSelectedText returned nil across all tiers (frontApp: \(frontBundleID, privacy: .public))")
        return nil
    }

    /// Rich capture goes straight to the clipboard because the Accessibility API only exposes
    /// plain text. When the copy yields nothing, the plain-text tiers run as usual.
    @MainActor
    static func grabSelectedDocument() async -> RichSourceDocument? {
        if isRichCaptureEnabled {
            if let document = await ClipboardGrabber.grabRichViaClipboard() {
                log.debug("grabSelectedDocument resolved via richClipboard")
                return document
            }
            log.debug("rich clipboard grab returned nil; falling back to plain-text tiers")
        }
        return await grabSelectedText().map(RichSourceDocument.plain)
    }
}
