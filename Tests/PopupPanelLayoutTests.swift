import AppKit
import SwiftUI
import Testing
@testable import MoePeek

@Suite(.serialized)
@MainActor
struct PopupPanelLayoutTests {
    @Test(arguments: [200, 350, 500], [12, 13, 16, 20])
    func longTextLayoutSettles(baselineHeight: Int, fontSize: Int) async throws {
        let preferences = LayoutTestPreferences(height: baselineHeight, fontSize: fontSize)
        defer { preferences.restore() }

        let coordinator = makeCoordinator()
        let outcome = await coordinator.ocrAndTranslate()
        #expect(outcome.shouldPresent)
        coordinator.isPinned = true
        let controller = PopupPanelController(coordinator: coordinator)
        defer { controller.dismiss() }
        let probe = ResizeProbe()
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: nil, queue: .main
        ) { notification in
            guard let panel = notification.object as? PopupPanel else { return }
            MainActor.assumeIsolated {
                probe.heights.append(panel.frame.height)
                if Thread.callStackSymbols.contains(where: { $0.contains("dispatchActions") || $0.contains("sendAction") }) {
                    probe.resizedDuringViewUpdate = true
                }
                // Bound a broken synchronous layout loop so the regression fails instead of hanging.
                if probe.heights.count > 30 { panel.orderOut(nil) }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        controller.showAtCursor()
        for _ in 0..<100 where !coordinator.allFinished {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.allFinished)
        try await Task.sleep(for: .milliseconds(300))
        let settledCount = probe.heights.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.isVisible)
        #expect(probe.heights.count <= 30, "Resize history: \(probe.heights)")
        #expect(probe.heights.count == settledCount)
        #expect(!probe.resizedDuringViewUpdate, "Automatic resizing reentered AppKit from a SwiftUI update action")
        if baselineHeight == 350 {
            #expect(!probe.heights.isEmpty, "Long results must still grow the popup")
        }
    }

    @Test func streamingResultsRespectManualResize() async throws {
        let preferences = LayoutTestPreferences(height: 350, fontSize: 12)
        defer { preferences.restore() }
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        defer { continuation.finish() }
        let coordinator = makeCoordinator(provider: LayoutTestProvider(stream: stream))
        coordinator.translate("Short source")
        coordinator.isPinned = true
        let controller = PopupPanelController(coordinator: coordinator)
        defer { controller.dismiss() }
        controller.showAtCursor()
        try await Task.sleep(for: .milliseconds(100))
        let visiblePanel = NSApp.windows.compactMap { $0 as? PopupPanel }.first(where: \.isVisible)
        let panel = try #require(visiblePanel)

        panel.isUserResizing = true
        let manualFrame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - 220, width: 450, height: 220)
        panel.setFrame(manualFrame, display: true)
        continuation.yield(longText)
        try await Task.sleep(for: .milliseconds(100))
        #expect(panel.frame == manualFrame)

        panel.manualResizeGeneration = coordinator.translationGeneration
        panel.isUserResizing = false
        continuation.yield(longText + "\n" + longText)
        continuation.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(coordinator.allFinished)
        #expect(panel.frame == manualFrame)
    }

    @Test func streamingResultsPreserveSourceInputScrollPosition() async throws {
        let preferences = LayoutTestPreferences(height: 350, fontSize: 12)
        defer { preferences.restore() }
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        defer { continuation.finish() }
        let coordinator = makeCoordinator(provider: LayoutTestProvider(stream: stream))
        let multiLineSource = (1...14).map { "Source line \($0): keep the top visible while streaming." }.joined(separator: "\n")
        coordinator.translate(multiLineSource)
        coordinator.isPinned = true
        let controller = PopupPanelController(coordinator: coordinator)
        defer { controller.dismiss() }
        controller.showAtCursor()
        try await Task.sleep(for: .milliseconds(250))

        let visiblePanel = NSApp.windows.compactMap { $0 as? PopupPanel }.first(where: \.isVisible)
        let panel = try #require(visiblePanel)
        let contentView = try #require(panel.contentView)
        let sourceTextView = try #require(findSourceTextView(in: contentView))
        let scrollView = try #require(sourceTextView.enclosingScrollView)

        #expect(sourceTextView.bounds.height > scrollView.contentView.bounds.height)
        #expect(abs(scrollView.contentView.bounds.origin.y) < 1)

        continuation.yield("First streamed chunk")
        try await Task.sleep(for: .milliseconds(100))
        #expect(abs(scrollView.contentView.bounds.origin.y) < 1)

        continuation.yield("First streamed chunk\nSecond streamed chunk with more lines\nThird line")
        continuation.finish()
        try await Task.sleep(for: .milliseconds(150))
        #expect(coordinator.allFinished)
        #expect(abs(scrollView.contentView.bounds.origin.y) < 1)
    }

    @Test func legacyScrollerDoesNotOscillateSourceInputHeight() async throws {
        let preferences = LayoutTestPreferences(
            width: 450,
            height: 700,
            inputHeight: 43,
            fontSize: 15,
            fontName: ""
        )
        defer { preferences.restore() }
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        defer { continuation.finish() }
        let coordinator = makeCoordinator(provider: LayoutTestProvider(stream: stream))
        coordinator.translate("Hi")
        coordinator.isPinned = true
        let controller = PopupPanelController(coordinator: coordinator)
        defer { controller.dismiss() }
        controller.showAtCursor()
        try await Task.sleep(for: .milliseconds(150))

        let visiblePanel = NSApp.windows.compactMap { $0 as? PopupPanel }.first(where: \.isVisible)
        let panel = try #require(visiblePanel)
        let contentView = try #require(panel.contentView)
        let sourceTextView = try #require(findSourceTextView(in: contentView))
        let scrollView = try #require(sourceTextView.enclosingScrollView)

        #expect(scrollView.scrollerStyle == .overlay)

        // Build text that wraps to 5 lines at full width and 6 lines once a legacy vertical
        // scroller narrows the text container, independent of locally installed custom fonts.
        let fullWidth = scrollView.bounds.width
        let legacyScrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let font = NSFont.popup(name: "", size: 15)
        let boundaryText = try #require(
            makeLegacyScrollerBoundaryText(
                font: font,
                fullWidth: fullWidth,
                narrowWidth: fullWidth - legacyScrollerWidth,
                targetLinesAtFullWidth: 5
            )
        )

        // Force legacy scrollers while the input box is still at its compact baseline height,
        // then feed the boundary text so the legacy scroller appears, grows the box, hides, and shrinks.
        scrollView.scrollerStyle = .legacy
        coordinator.translate(boundaryText)
        try await Task.sleep(for: .milliseconds(250))

        var samples: [(scrollH: CGFloat, contentW: CGFloat, contentH: CGFloat, textH: CGFloat, scrollerHidden: Bool)] = []
        for i in 0..<10 {
            continuation.yield("Chunk \(i): " + String(repeating: "译文", count: i + 1))
            try await Task.sleep(for: .milliseconds(40))
            samples.append((
                scrollView.frame.height,
                scrollView.contentSize.width,
                scrollView.contentSize.height,
                sourceTextView.frame.height,
                scrollView.verticalScroller?.isHidden ?? true
            ))
        }
        continuation.finish()
        try await Task.sleep(for: .milliseconds(100))

        let uniqueHeights = Set(samples.map { Int($0.scrollH.rounded()) })
        let uniqueWidths = Set(samples.map { Int($0.contentW.rounded()) })
        #expect(
            uniqueHeights.count == 1 && uniqueWidths.count == 1,
            "Source input oscillated: \(samples)"
        )
        #expect(samples.last?.scrollerHidden == true, "Expected settled 5-line text without scroller: \(samples)")
    }

    private func makeLegacyScrollerBoundaryText(
        font: NSFont,
        fullWidth: CGFloat,
        narrowWidth: CGFloat,
        targetLinesAtFullWidth: Int
    ) -> String? {
        let baseWords = [
            "layout", "wrapping", "boundary", "content", "panel", "scroll", "height", "width",
            "translate", "streaming", "update", "window", "editor", "source", "results",
        ]
        var words: [String] = []
        for index in 0..<120 {
            words.append(baseWords[index % baseWords.count])
            let candidate = words.joined(separator: " ")
            let fullLines = measuredLineCount(for: candidate, font: font, width: fullWidth)
            let narrowLines = measuredLineCount(for: candidate, font: font, width: narrowWidth)
            if fullLines == targetLinesAtFullWidth && narrowLines > targetLinesAtFullWidth {
                return candidate
            }
        }
        return nil
    }

    private func measuredLineCount(for text: String, font: NSFont, width: CGFloat) -> Int {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        var lineCount = 0
        var glyphIndex = 0
        while glyphIndex < layoutManager.numberOfGlyphs {
            var lineRange = NSRange()
            layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineRange)
            lineCount += 1
            glyphIndex = NSMaxRange(lineRange)
        }
        return lineCount
    }

    private func findSourceTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView,
           textView.identifier?.rawValue == PopupPanelViewIdentifier.sourceInputTextView
        {
            return textView
        }
        for subview in view.subviews {
            if let match = findSourceTextView(in: subview) {
                return match
            }
        }
        return nil
    }

    @Test func dismissAndReopenDiscardsPendingResize() async throws {
        let preferences = LayoutTestPreferences(height: 350, fontSize: 12)
        defer { preferences.restore() }
        let coordinator = makeCoordinator()
        let controller = PopupPanelController(coordinator: coordinator)
        defer { controller.dismiss() }
        coordinator.translate(longText)
        coordinator.isPinned = true
        controller.showAtCursor()
        controller.dismiss()

        coordinator.translate("Short result")
        coordinator.isPinned = true
        controller.showAtCursor()
        try await Task.sleep(for: .milliseconds(200))
        let visiblePanel = NSApp.windows.compactMap { $0 as? PopupPanel }.first(where: \.isVisible)
        let panel = try #require(visiblePanel)
        #expect(coordinator.allFinished)
        #expect(panel.frame.height == 350)
        controller.dismiss()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!controller.isVisible)
    }

    private var longText: String {
        Array(repeating: "A network setting can change the routing of application traffic. Some system services use separate connections to maintain expected device functionality.", count: 3).joined(separator: "\n")
    }

    private func makeCoordinator(provider: LayoutTestProvider = LayoutTestProvider()) -> TranslationCoordinator {
        let registry = TranslationProviderRegistry(
            providers: [provider],
            enabledProviderIDs: { [provider.id] },
            providerOrder: { [provider.id] },
            onDemandProviderIDs: { [] }
        )
        let text = longText
        return TranslationCoordinator(
            permissionManager: LayoutTestPermissions(),
            registry: registry,
            captureOCR: { text }
        )
    }
}

@MainActor
private struct LayoutTestPreferences {
    private let previous = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)

    init(
        width: Int = 450,
        height: Int,
        inputHeight: Int = 48,
        fontSize: Int,
        fontName: String = ""
    ) {
        // Override only this process; never persist test dimensions to the user's app settings.
        UserDefaults.standard.setVolatileDomain(previous.merging([
            "popupDefaultWidth": width,
            "popupDefaultHeight": height,
            "popupInputHeight": inputHeight,
            "popupFontSize": fontSize,
            "popupFontName": fontName,
            "popupRememberPosition": false,
            "ttsAutoPlaySource": false,
            "ttsAutoPlayTarget": false,
        ]) { _, new in new }, forName: UserDefaults.argumentDomain)
    }

    func restore() {
        UserDefaults.standard.setVolatileDomain(previous, forName: UserDefaults.argumentDomain)
    }
}

@MainActor
private final class LayoutTestPermissions: PermissionChecking {
    let isAccessibilityGranted = true
    let isScreenRecordingGranted = true
}

@MainActor
private final class ResizeProbe {
    var heights: [CGFloat] = []
    var resizedDuringViewUpdate = false
}

private struct LayoutTestProvider: TranslationProvider {
    var stream: AsyncThrowingStream<String, Error>?
    let id = "layout-test"
    let displayName = "Layout Test"
    let iconSystemName = "character.bubble"
    let supportsStreaming = true
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    func translateStream(_ text: String, from sourceLang: String?, to targetLang: String) -> AsyncThrowingStream<String, Error> {
        if let stream { return stream }
        return AsyncThrowingStream { continuation in
            continuation.yield(text)
            continuation.finish()
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}
