import AppKit
import Carbon.HIToolbox
import Defaults
import os

enum ClipboardGrabber {
    private static let log = Logger(subsystem: "com.nahida.MoePeek", category: "ClipboardGrabber")
    @MainActor private static let accessGate = ClipboardAccessGate()

    /// Tag applied to synthetic CGEvents so the keyboard monitor can distinguish
    /// our simulated ⌘+C from a real user keypress.
    private static let syntheticEventTag: Int64 = 0x4D6F6550 // "MoeP"

    /// Grab selected text by simulating ⌘+C and reading the clipboard.
    /// - Parameter skipIfScreenshotOverlay: When `true` (used by automatic mouse-drag detection),
    ///   skips synthesizing `⌘C` while a screenshot capture overlay covers a display. Explicit
    ///   user-triggered shortcuts pass `false` so a lingering overlay cannot block translation.
    @MainActor static func grabViaClipboard(skipIfScreenshotOverlay: Bool = false) async -> String? {
        await grab(skipIfScreenshotOverlay: skipIfScreenshotOverlay) { pasteboard in
            pasteboard.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// Like `grabViaClipboard`, but keeps formatting and embedded images when the source app
    /// provides them. Falls back to the plain string, so nil means the copy produced nothing.
    @MainActor static func grabRichViaClipboard(skipIfScreenshotOverlay: Bool = false) async -> RichSourceDocument? {
        guard let payload = await grab(
            skipIfScreenshotOverlay: skipIfScreenshotOverlay,
            RichTextImporter.payload(from:)
        ) else { return nil }
        return await RichTextImporter.document(from: payload)
    }

    /// Read only after any simulated copy has restored the original clipboard.
    @MainActor static func readStable<Value: Sendable>(
        _ read: @MainActor (NSPasteboard) -> Value?
    ) async -> Value? {
        await withStableAccess { read($0) }
    }

    /// Keep clipboard operations exclusive until a pending simulated copy has been restored.
    @MainActor static func withStableAccess<Value: Sendable>(
        to pasteboard: NSPasteboard = .general,
        _ access: @MainActor (NSPasteboard) async -> Value?
    ) async -> Value? {
        guard await accessGate.acquire() else { return nil }
        defer { accessGate.release() }
        return await access(pasteboard)
    }

    /// Simulates ⌘+C, hands the updated pasteboard to `read`, then restores the previous
    /// clipboard content unless an external modification (real user ⌘+C) was detected.
    @MainActor private static func grab<Value: Sendable>(
        skipIfScreenshotOverlay: Bool,
        _ read: @MainActor (NSPasteboard) -> Value?
    ) async -> Value? {
        guard await accessGate.acquire() else {
            log.debug("access gate acquire cancelled")
            return nil
        }
        defer { accessGate.release() }

        // Skip synthesizing ⌘C during automatic mouse-drag detection while a screenshot tool's
        // capture overlay is on screen — it would swallow the keypress as its own shortcut and
        // abort the capture. See issue #67.
        if skipIfScreenshotOverlay, ScreenshotOverlayDetector.isCapturingScreenshot() {
            log.debug("skipped simulated Cmd+C: screenshot overlay active")
            return nil
        }

        let pasteboard = NSPasteboard.general
        let previousCount = pasteboard.changeCount

        // Save current clipboard contents — preserve ALL types per item for full fidelity
        let savedItems: [[(NSPasteboard.PasteboardType, Data)]]? = pasteboard.pasteboardItems?.compactMap { item in
            let pairs = item.types.compactMap { type -> (NSPasteboard.PasteboardType, Data)? in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return pairs.isEmpty ? nil : pairs
        }

        // Install a temporary keyboard monitor to detect real user ⌘+C during the grab window.
        // Our synthetic events are tagged with `syntheticEventTag` via eventSourceUserData.
        let userCopied = OSAllocatedUnfairLock(initialState: false)
        let keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command),
               event.keyCode == 0x08, // 'c'
               event.cgEvent?.getIntegerValueField(.eventSourceUserData) != syntheticEventTag {
                userCopied.withLock { $0 = true }
            }
        }
        defer { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }

        guard !Task.isCancelled else {
            log.debug("cancelled before simulated Cmd+C")
            return nil
        }
        guard simulateCopy() else {
            return nil
        }

        // Once ⌘C has been emitted, cancellation must not abandon its delayed pasteboard write.
        // Complete the bounded wait and restoration flow, then suppress the returned value.
        let timeoutMs = Defaults[.clipboardTimeout]
        let startTime = Date()
        let deadline = startTime.addingTimeInterval(Double(timeoutMs) / 1000.0)
        let didChange = await waitForPasteboardChange(
            previousCount: previousCount,
            deadline: deadline,
            changeCount: { pasteboard.changeCount },
            wait: { await sleepIgnoringCancellation(for: .milliseconds(20)) }
        )

        // If changeCount didn't change, ⌘C copied nothing — don't return stale clipboard content
        guard didChange else {
            let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
            let secureInput = IsSecureEventInputEnabled()
            log.debug(
                "pasteboard changeCount unchanged after \(timeoutMs, privacy: .public)ms (count: \(previousCount, privacy: .public), frontApp: \(frontBundleID, privacy: .public), secureInput: \(secureInput, privacy: .public))"
            )
            return nil
        }

        let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
        let postCopyCount = pasteboard.changeCount

        // Detect file URLs (e.g. Finder items) — only match file:// URLs,
        // not web URLs which may accompany normal text copies.
        let isFileSelection = pasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )

        let value = (isFileSelection || Task.isCancelled) ? nil : read(pasteboard)

        if isFileSelection {
            log.debug("skipped file URL selection on pasteboard")
        } else if value == nil, !Task.isCancelled {
            let types = pasteboard.types?.map(\.rawValue).joined(separator: ",") ?? "none"
            log.debug("pasteboard changed but reader returned nil (types: \(types, privacy: .public))")
        }

        // 30ms grace period: if the user's real ⌘+C arrives slightly after our polling
        // finishes, the changeCount will bump again.
        await sleepIgnoringCancellation(for: .milliseconds(30))

        let externalModification = pasteboard.changeCount != postCopyCount || userCopied.withLock { $0 }

        // Restore previous clipboard ONLY if no external modification was detected
        if !externalModification {
            pasteboard.clearContents()
            if let savedItems {
                let items = savedItems.map { itemTypes -> NSPasteboardItem in
                    let item = NSPasteboardItem()
                    for (type, data) in itemTypes {
                        item.setData(data, forType: type)
                    }
                    return item
                }
                pasteboard.writeObjects(items)
            }
        }
        // Otherwise skip restore — preserve the user's clipboard content

        if Task.isCancelled {
            log.debug("cancelled during clipboard grab (restored: \(!externalModification, privacy: .public))")
            return nil
        }
        if value != nil {
            log.debug("clipboard grab succeeded (elapsedMs: \(elapsedMs, privacy: .public), restored: \(!externalModification, privacy: .public))")
        }
        return value
    }

    @MainActor
    static func waitForPasteboardChange(
        previousCount: Int,
        deadline: Date,
        changeCount: @MainActor () -> Int,
        wait: @MainActor () async -> Void
    ) async -> Bool {
        while changeCount() == previousCount, Date() < deadline {
            await wait()
        }
        return changeCount() != previousCount
    }

    private static func sleepIgnoringCancellation(for duration: Duration) async {
        await Task.detached {
            try? await Task.sleep(for: duration)
        }.value
    }

    @discardableResult
    private static func simulateCopy() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true) // 'c'
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false)

        guard let keyDown, let keyUp else {
            log.error(
                "failed to create synthetic Cmd+C CGEvent (sourceAvailable: \(source != nil, privacy: .public), keyDown: \(keyDown != nil, privacy: .public), keyUp: \(keyUp != nil, privacy: .public))"
            )
            return false
        }

        keyDown.flags = .maskCommand
        keyDown.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        keyDown.post(tap: .cgSessionEventTap)

        keyUp.flags = .maskCommand
        keyUp.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        keyUp.post(tap: .cgSessionEventTap)
        return true
    }
}

/// Keeps capture, snapshot reads, and writes exclusive across suspension points.
@MainActor
final class ClipboardAccessGate {
    private var isLocked = false

    func acquire() async -> Bool {
        while isLocked {
            do {
                try await Task.sleep(for: .milliseconds(10))
            } catch {
                return false
            }
        }
        guard !Task.isCancelled else { return false }
        isLocked = true
        return true
    }

    func release() {
        isLocked = false
    }
}
