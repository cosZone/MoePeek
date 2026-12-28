import CoreGraphics
import Foundation
import Testing
@testable import MoePeek

@MainActor
@Suite struct ClipboardGrabberTests {
    @Test func cancelledWaiterDoesNotReleaseActiveCapture() async {
        let gate = ClipboardAccessGate()
        #expect(await gate.acquire())
        let cancelled = Task { await gate.acquire() }
        cancelled.cancel()
        #expect(await cancelled.value == false)
        var acquired = false
        let next = Task {
            guard await gate.acquire() else { return }
            acquired = true
            gate.release()
        }
        await Task.yield()
        #expect(!acquired)
        gate.release()
        await next.value
        #expect(acquired)
    }

    @Test func cancelledWaitStillObservesDelayedPasteboardChange() async {
        var changeCount = 0
        var waitCount = 0
        var observedCancellation = false

        let task = Task { @MainActor in
            await ClipboardGrabber.waitForPasteboardChange(
                previousCount: 0,
                deadline: Date().addingTimeInterval(1),
                changeCount: { changeCount },
                wait: {
                    observedCancellation = Task.isCancelled
                    waitCount += 1
                    if waitCount == 2 {
                        changeCount = 1
                    }
                }
            )
        }
        task.cancel()

        #expect(await task.value)
        #expect(observedCancellation)
        #expect(waitCount == 2)
    }
}

@Suite struct ScreenshotOverlayDetectorTests {
    private let primaryDisplay = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let secondaryDisplay = CGRect(x: 1728, y: 0, width: 1440, height: 900)
    private let overlayLayer = ScreenshotOverlayDetector.minimumOverlayLayer

    @Test func ignoresZeroAlphaFullscreenWindowFromCaptureToolOrFrontmostApp() {
        let windows = [
            ScreenshotOverlayDetector.WindowSnapshot(
                layer: 1000,
                alpha: 0,
                bounds: primaryDisplay,
                ownerPID: 101,
                ownerName: "screencaptureui",
                bundleIdentifier: "com.apple.screencaptureui"
            ),
            ScreenshotOverlayDetector.WindowSnapshot(
                layer: overlayLayer,
                alpha: 0,
                bounds: primaryDisplay,
                ownerPID: 202,
                ownerName: "Browser",
                bundleIdentifier: "com.example.browser"
            ),
        ]

        let match = ScreenshotOverlayDetector.matchingOverlay(
            in: windows,
            displays: [primaryDisplay],
            frontmostPID: 202
        )
        #expect(match == nil)
    }

    @Test func ignoresLowLayerFullscreenWindowsBelowMenuBarLevel() {
        let windows = [
            ScreenshotOverlayDetector.WindowSnapshot(
                layer: 3, // kCGFloatingWindowLevel
                alpha: 1,
                bounds: primaryDisplay,
                ownerPID: 202,
                ownerName: "Browser",
                bundleIdentifier: "com.example.browser"
            ),
            ScreenshotOverlayDetector.WindowSnapshot(
                layer: overlayLayer - 1, // e.g. Notification Center (layer 23)
                alpha: 1,
                bounds: primaryDisplay,
                ownerPID: 101,
                ownerName: "CleanShot X",
                bundleIdentifier: "pl.maketheweb.cleanshotx"
            ),
        ]

        let match = ScreenshotOverlayDetector.matchingOverlay(
            in: windows,
            displays: [primaryDisplay],
            frontmostPID: 202
        )
        #expect(match == nil)
    }

    @Test func detectsVisibleHighLayerCaptureToolOverlayCaseInsensitively() {
        let overlay = ScreenshotOverlayDetector.WindowSnapshot(
            layer: 1000,
            alpha: 1,
            bounds: primaryDisplay,
            ownerPID: 303,
            ownerName: "Snipaste",
            bundleIdentifier: "com.Snipaste"
        )

        let match = ScreenshotOverlayDetector.matchingOverlay(
            in: [overlay],
            displays: [primaryDisplay],
            frontmostPID: 202
        )
        #expect(match == overlay)
    }

    @Test func detectsVisibleHighLayerFrontmostOverlayOnSecondaryDisplay() {
        let overlay = ScreenshotOverlayDetector.WindowSnapshot(
            layer: overlayLayer,
            alpha: 0.5,
            bounds: secondaryDisplay,
            ownerPID: 404,
            ownerName: "UnlistedCapture",
            bundleIdentifier: "com.example.capture"
        )

        let match = ScreenshotOverlayDetector.matchingOverlay(
            in: [overlay],
            displays: [primaryDisplay, secondaryDisplay],
            frontmostPID: 404
        )
        #expect(match == overlay)
    }

    @Test func ignoresNonFrontmostNonCaptureToolAndResidentCaptureWindows() {
        let windows = [
            ScreenshotOverlayDetector.WindowSnapshot(
                layer: 1000,
                alpha: 1,
                bounds: primaryDisplay,
                ownerPID: 505,
                ownerName: "ScreenDimmer",
                bundleIdentifier: "com.example.dimmer"
            ),
            ScreenshotOverlayDetector.WindowSnapshot(
                layer: 1000,
                alpha: 1,
                bounds: CGRect(x: 100, y: 100, width: 500, height: 400),
                ownerPID: 606,
                ownerName: "CleanShot X",
                bundleIdentifier: "pl.maketheweb.cleanshotx"
            ),
        ]

        let match = ScreenshotOverlayDetector.matchingOverlay(
            in: windows,
            displays: [primaryDisplay],
            frontmostPID: 202
        )
        #expect(match == nil)
    }
}
