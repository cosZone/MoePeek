import AppKit
import CoreGraphics
import os

/// Detects whether a screenshot tool is mid-capture.
///
/// Region-capture tools (CleanShot X, Shottr, Cap, macOS native screenshot, …) present a
/// fullscreen overlay that swallows keyboard shortcuts. Automatic Tier 3 grabs from
/// `SelectionMonitor` synthesize `⌘C`, which such an overlay interprets as *its own* "copy
/// capture" shortcut and aborts the capture flow. Callers consult this before synthesizing
/// `⌘C` on automatic mouse-drag detection so they can skip it while a capture overlay is on
/// screen. See issue #67.
enum ScreenshotOverlayDetector {
    private static let log = Logger(subsystem: "com.nahida.MoePeek", category: "ScreenshotOverlayDetector")

    /// Snapshot of a window from `CGWindowListCopyWindowInfo` used for overlay detection.
    struct WindowSnapshot: Sendable, Equatable {
        let layer: Int
        let alpha: Double
        let bounds: CGRect
        let ownerPID: pid_t
        let ownerName: String?
        let bundleIdentifier: String?
    }

    /// Bundle IDs of screenshot tools known to present a shortcut-capturing overlay, lowercased
    /// for case-insensitive comparison (Snipaste ships a mixed-case identifier).
    private static let captureToolBundleIDs: Set<String> = [
        "pl.maketheweb.cleanshotx",  // CleanShot X
        "com.apple.screencaptureui", // macOS native screenshot
        "cc.ffitch.shottr",          // Shottr
        "so.cap.desktop",            // Cap
        "com.zzd.xnip",              // Xnip
        "com.snipaste",              // Snipaste
    ]

    /// Fraction of a display an overlay must cover to read as an active capture. Demanding
    /// near-full coverage keeps a capture tool's *resident* windows — a Snipaste pinned
    /// screenshot, a CleanShot annotation — from registering as a capture in progress, which
    /// would disable clipboard grabbing for as long as they stayed on screen.
    private static let displayCoverageThreshold: CGFloat = 0.9

    /// Minimum window layer for a fullscreen screenshot capture overlay. Real capture overlays
    /// cover the menu bar and Dock (`kCGMainMenuWindowLevel` = 24 and above), whereas floating
    /// panels (3), modal sheets (8), utility windows (19), and Notification Center (23) sit
    /// below it.
    static let minimumOverlayLayer: Int = Int(CGWindowLevelForKey(.mainMenuWindow))

    /// True when a screenshot capture appears to be in progress.
    ///
    /// Looks for a visible (`alpha > 0`), menu-bar-or-above-layer window covering a whole
    /// display, owned by either a known capture tool or the frontmost app. The frontmost check
    /// extends the fix to unlisted tools while still ignoring persistent background overlays
    /// (screen dimmers, pinned images), which never hold focus while the user is selecting text
    /// elsewhere.
    @MainActor
    static func isCapturingScreenshot() -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            log.debug("CGWindowListCopyWindowInfo returned nil")
            return false
        }

        let displays = displayRectsInWindowSpace()
        guard !displays.isEmpty else { return false }
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        // Pre-filter cheaply before allocating NSRunningApplication for bundle ID lookup.
        let candidates: [WindowSnapshot] = windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int,
                  layer >= minimumOverlayLayer,
                  let boundsDictionary = window[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  coversWholeDisplay(bounds, displays),
                  let pidValue = window[kCGWindowOwnerPID as String] as? Int,
                  let pid = pid_t(exactly: pidValue)
            else { return nil }

            let alpha = (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0 else { return nil }

            let ownerName = window[kCGWindowOwnerName as String] as? String
            let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return WindowSnapshot(
                layer: layer,
                alpha: alpha,
                bounds: bounds,
                ownerPID: pid,
                ownerName: ownerName,
                bundleIdentifier: bundleID
            )
        }

        guard let match = matchingOverlay(in: candidates, displays: displays, frontmostPID: frontmostPID) else {
            return false
        }

        let frontmostMatch = frontmostPID == match.ownerPID
        log.debug(
            "screenshot overlay detected (owner: \(match.ownerName ?? "?", privacy: .public), bundleID: \(match.bundleIdentifier ?? "?", privacy: .public), pid: \(match.ownerPID, privacy: .public), layer: \(match.layer, privacy: .public), alpha: \(match.alpha, privacy: .public), frontmostMatch: \(frontmostMatch, privacy: .public))"
        )
        return true
    }

    /// Pure matching logic for unit testing and production use.
    static func matchingOverlay(
        in windows: [WindowSnapshot],
        displays: [CGRect],
        frontmostPID: pid_t?
    ) -> WindowSnapshot? {
        guard !displays.isEmpty else { return nil }

        for window in windows {
            guard window.layer >= minimumOverlayLayer,
                  window.alpha > 0,
                  coversWholeDisplay(window.bounds, displays)
            else { continue }

            if let frontmostPID, window.ownerPID == frontmostPID {
                return window
            }
            if let bundleID = window.bundleIdentifier,
               captureToolBundleIDs.contains(bundleID.lowercased()) {
                return window
            }
        }
        return nil
    }

    /// `NSScreen.frame` measures from the bottom-left of the primary display while
    /// `kCGWindowBounds` measures from its top-left, so flip the screen rects before comparing.
    @MainActor
    private static func displayRectsInWindowSpace() -> [CGRect] {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return [] }
        return NSScreen.screens.map { screen in
            let frame = screen.frame
            return CGRect(x: frame.minX, y: primaryMaxY - frame.maxY, width: frame.width, height: frame.height)
        }
    }

    /// Compares the overlay against each display individually — a threshold derived from the
    /// largest display would miss a fullscreen overlay on a small secondary monitor.
    private static func coversWholeDisplay(_ rect: CGRect, _ displays: [CGRect]) -> Bool {
        displays.contains { display in
            let overlap = display.intersection(rect)
            return overlap.width * overlap.height >= display.width * display.height * displayCoverageThreshold
        }
    }
}
