import AppKit
import Defaults
import KeyboardShortcuts
import SwiftUI

/// Editable source text input with Enter to translate, Shift+Enter for newline.
struct SourceInputView: View {
    @Binding var text: String
    let sourceLanguage: String
    let onSubmit: () -> Void
    let onCopyAndClose: () -> Void
    let onSwapLanguages: () -> Void
    var onContentHeightChange: ((CGFloat) -> Void)?
    var attachments: [String: SourceImageAttachment] = [:]
    @Default(.popupFontSize) private var fontSize
    @Default(.sourceViewMode) private var sourceViewMode
    @Default(.captureRichText) private var captureRichText
    @Default(.popupFontName) private var fontName
    @Default(.ttsAccent) private var ttsAccent
    @Environment(\.ttsCoordinator) private var ttsCoordinator
    // Keyboard shortcuts only reach the panel when it is the key window (e.g. selection
    // translation shows the panel without focus); dim the hints when they wouldn't work.
    @State private var isWindowKey = false
    @State private var swapShortcut = SwapLanguagesShortcut.current
    @State private var footerHeight: CGFloat = 0
    @State private var lastEditorHeight: CGFloat?

    /// Plain selections keep the editor; the read-only rich view only appears for rich captures.
    private var offersRichView: Bool {
        (captureRichText || !attachments.isEmpty) && MarkdownSupport.looksLikeMarkdown(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if offersRichView && sourceViewMode == .rich {
                ScrollView {
                    MarkdownResultView(
                        text: text,
                        font: .popup(name: fontName, size: CGFloat(fontSize)),
                        attachments: attachments,
                        showsAttachments: true
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, SupportedLanguages.isRightToLeft(sourceLanguage) ? .rightToLeft : .leftToRight)
                }
                .frame(maxHeight: .infinity)
                .background { InteractiveMarker() }
            } else {
                SourceTextEditor(
                    text: $text,
                    fontSize: CGFloat(fontSize),
                    fontName: fontName,
                    writingDirection: SupportedLanguages.isRightToLeft(sourceLanguage) ? .rightToLeft : .natural,
                    onSubmit: onSubmit,
                    onCopyAndClose: onCopyAndClose,
                    onSwapLanguages: onSwapLanguages,
                    onWindowKeyChange: { isKey in
                        isWindowKey = isKey
                    },
                    onContentHeightChange: { editorHeight in
                        lastEditorHeight = editorHeight
                        onContentHeightChange?(sourceInputHeight(forEditorHeight: editorHeight))
                    }
                )
                .frame(maxHeight: .infinity)
                .background { InteractiveMarker() }
            }

            HStack(spacing: 4) {
                if let ttsCoordinator {
                    let spokenText = MarkdownSupport.speakableText(text)
                    let speaking = ttsCoordinator.isPlaying(spokenText)
                    Button {
                        if speaking {
                            ttsCoordinator.stop()
                        } else {
                            ttsCoordinator.speak(spokenText, language: sourceLanguage)
                        }
                    } label: {
                        Image(systemName: speaking ? "speaker.wave.3.fill" : "speaker.wave.2")
                            .font(.popup(name: fontName, size: CGFloat(fontSize - 2)))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Speak source text")
                    .background { InteractiveMarker() }

                    if sourceLanguage.hasPrefix("en") {
                        Text(ttsAccent.shortLabel)
                            .font(.popup(name: fontName, size: CGFloat(fontSize - 4)))
                            .foregroundStyle(.secondary)
                    }
                }

                if offersRichView {
                    Picker("View", selection: $sourceViewMode) {
                        Text("Edit").tag(SourceViewMode.editor)
                        Text("Rich Text").tag(SourceViewMode.rich)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                    .labelsHidden()
                    .fixedSize()
                    .help("Switch source view")
                    .background { InteractiveMarker() }
                }

                Spacer()

                Text(shortcutHint)
                    .font(.popup(name: fontName, size: CGFloat(fontSize - 4)))
                    .foregroundStyle(.quaternary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
                    .opacity(isWindowKey ? 1 : 0.4)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                guard abs(newHeight - footerHeight) > 0.5 else { return }
                footerHeight = newHeight
                if let lastEditorHeight {
                    onContentHeightChange?(sourceInputHeight(forEditorHeight: lastEditorHeight))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SwapLanguagesShortcut.didChangeNotification)) { _ in
            swapShortcut = SwapLanguagesShortcut.current
        }
    }

    /// The swap shortcut is user-configurable, so the hint shows whatever is currently
    /// bound and drops that segment entirely once the user clears the binding.
    private var shortcutHint: String {
        let base = String(localized: "↵ Translate · ⌘↵ Copy & Close · ⇧↵ Newline")
        guard let swap = swapShortcut else { return base }
        return base + String(localized: " · \(swap.description) Swap")
    }

    private var fallbackFooterHeight: CGFloat {
        let hintSize = max(CGFloat(fontSize - 4), 8)
        return NSFont.popup(name: fontName, size: hintSize).lineHeight + 4
    }

    private func sourceInputHeight(forEditorHeight editorHeight: CGFloat) -> CGFloat {
        let chromeHeight = max(footerHeight + 2, fallbackFooterHeight) + 4
        return ceil(editorHeight + chromeHeight)
    }
}

private struct SourceTextEditor: NSViewRepresentable {
    @Binding var text: String
    let fontSize: CGFloat
    let fontName: String
    let writingDirection: NSWritingDirection
    let onSubmit: () -> Void
    let onCopyAndClose: () -> Void
    let onSwapLanguages: () -> Void
    let onWindowKeyChange: (Bool) -> Void
    let onContentHeightChange: (CGFloat) -> Void

    private var resolvedFont: NSFont {
        .popup(name: fontName, size: fontSize)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> SourceScrollView {
        let coordinator = context.coordinator
        let scrollView = SourceScrollView()
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false

        let contentSize = scrollView.contentSize
        let textView = SubmitAwareTextView(frame: NSRect(origin: .zero, size: contentSize))
        textView.identifier = NSUserInterfaceItemIdentifier(PopupPanelViewIdentifier.sourceInputTextView)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.delegate = coordinator
        textView.textContainerInset = .zero
        textView.onSubmit = onSubmit
        textView.onCopyAndClose = onCopyAndClose
        textView.onSwapLanguages = onSwapLanguages
        textView.onWindowKeyChange = onWindowKeyChange
        textView.textContainer?.containerSize = NSSize(
            width: contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        scrollView.documentView = textView
        textView.applyDisplayAttributes(font: resolvedFont, writingDirection: writingDirection)
        textView.setExternalText(text)
        coordinator.textView = textView
        coordinator.onContentHeightChange = onContentHeightChange
        scrollView.onContentSizeChange = { [weak coordinator, weak textView] size in
            guard let coordinator, let textView else { return }
            if textView.updateLayoutIfNeeded(for: size) {
                coordinator.reportContentHeight()
            }
        }

        // First-responder is established by `SubmitAwareTextView.viewDidMoveToWindow`
        // (event-driven, no polling). Initial content height is reported here as soon
        // as layout settles.
        Task { @MainActor in
            coordinator.reportContentHeight()
        }

        return scrollView
    }

    func updateNSView(_ nsView: SourceScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }

        let coordinator = context.coordinator
        coordinator.onContentHeightChange = onContentHeightChange
        let attributesChanged = textView.applyDisplayAttributesIfNeeded(
            font: resolvedFont,
            writingDirection: writingDirection
        )
        let layoutChanged = textView.updateLayoutIfNeeded(for: nsView.contentSize)
        let textChanged = textView.string != text

        if textChanged {
            textView.setExternalText(text)
        }

        textView.onSubmit = onSubmit
        textView.onCopyAndClose = onCopyAndClose
        textView.onSwapLanguages = onSwapLanguages
        textView.onWindowKeyChange = onWindowKeyChange

        if attributesChanged || layoutChanged || textChanged {
            coordinator.reportContentHeight()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        weak var textView: SubmitAwareTextView?
        var onContentHeightChange: ((CGFloat) -> Void)?
        private var lastReportedContentHeight: CGFloat?

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? SubmitAwareTextView else { return }
            textView.refreshDisplay()
            text = textView.string
            reportContentHeight()
        }

        func reportContentHeight() {
            guard let textView, textView.bounds.width > 1 else { return }
            let height = textView.measuredContentHeight()
            guard lastReportedContentHeight.map({ abs($0 - height) > 0.5 }) ?? true else { return }
            lastReportedContentHeight = height
            let onContentHeightChange = onContentHeightChange
            DispatchQueue.main.async {
                onContentHeightChange?(height)
            }
        }
    }
}

/// Keeps vertical scroller visibility in sync with actual text height rather than the
/// text view's `minSize` padding, preventing legacy-scroller width/height oscillation
/// when the auto-sizing input box shrinks.
private final class SourceScrollView: NSScrollView {
    var onContentSizeChange: ((NSSize) -> Void)?
    private var isTiling = false
    private var lastLayoutWidth: CGFloat?

    override func tile() {
        guard !isTiling else { return }
        isTiling = true
        defer { isTiling = false }

        let textView = documentView as? SubmitAwareTextView
        if let textView, textView.bounds.width > 1 {
            let contentHeight = textView.measuredContentHeight()
            textView.minSize = NSSize(width: 0, height: 0)
            if abs(textView.frame.height - contentHeight) > 0.5 {
                textView.frame.size.height = contentHeight
            }
        }

        super.tile()

        if let textView {
            let targetMinHeight = contentSize.height
            textView.minSize = NSSize(width: 0, height: targetMinHeight)
            if textView.frame.height < targetMinHeight {
                textView.frame.size.height = targetMinHeight
            }
        }
    }

    override func layout() {
        super.layout()
        let size = contentSize
        guard size.width > 1 else { return }
        if lastLayoutWidth.map({ abs($0 - size.width) > 0.5 }) ?? true {
            lastLayoutWidth = size.width
            onContentSizeChange?(size)
        }
    }
}

private final class SubmitAwareTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCopyAndClose: (() -> Void)?
    var onSwapLanguages: (() -> Void)?
    var onWindowKeyChange: ((Bool) -> Void)?
    private var displayFont: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    private var displayWritingDirection: NSWritingDirection = .natural
    private var displayParagraphStyle: NSParagraphStyle = .default
    private var hasAppliedDisplayAttributes = false
    private var lastLayoutContentSize: NSSize?

    /// Right-to-left source languages get an explicit RTL base direction (right-aligned);
    /// everything else keeps natural, per-paragraph direction.
    private static func paragraphStyle(for direction: NSWritingDirection) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = direction
        style.alignment = .natural
        return style
    }

    @discardableResult
    func applyDisplayAttributesIfNeeded(
        font: NSFont,
        writingDirection: NSWritingDirection
    ) -> Bool {
        guard !hasAppliedDisplayAttributes
            || displayFont != font
            || displayWritingDirection != writingDirection
        else {
            return false
        }
        applyDisplayAttributes(font: font, writingDirection: writingDirection)
        return true
    }

    func applyDisplayAttributes(font: NSFont, writingDirection: NSWritingDirection? = nil) {
        displayFont = font
        hasAppliedDisplayAttributes = true
        if let writingDirection {
            displayWritingDirection = writingDirection
            displayParagraphStyle = Self.paragraphStyle(for: writingDirection)
        }
        self.font = displayFont
        textColor = .labelColor
        insertionPointColor = .labelColor
        typingAttributes = mergedTypingAttributes()
        selectedTextAttributes = [
            .foregroundColor: NSColor.selectedTextColor,
            .backgroundColor: NSColor.selectedTextBackgroundColor,
        ]
        applyDisplayAttributesToTextStorage()
        refreshDisplay()
    }

    func setExternalText(_ newValue: String) {
        string = newValue
        typingAttributes = mergedTypingAttributes()
        applyDisplayAttributesToTextStorage()
        setSelectedRange(NSRange(location: (newValue as NSString).length, length: 0))
        refreshDisplay()
        scrollToTop()
    }

    @discardableResult
    func updateLayoutIfNeeded(for contentSize: NSSize) -> Bool {
        guard contentSize.width > 1 else { return false }
        if let lastLayoutContentSize,
           abs(lastLayoutContentSize.width - contentSize.width) <= 0.5,
           abs(lastLayoutContentSize.height - contentSize.height) <= 0.5
        {
            return false
        }
        lastLayoutContentSize = contentSize

        let savedOrigin = enclosingScrollView?.contentView.bounds.origin
        minSize = NSSize(width: 0, height: contentSize.height)
        if let textContainer {
            textContainer.containerSize = NSSize(
                width: contentSize.width,
                height: CGFloat.greatestFiniteMagnitude
            )
            textContainer.widthTracksTextView = true
        }
        frame.size.width = contentSize.width
        refreshDisplay()
        if let savedOrigin {
            restoreScrollOrigin(savedOrigin)
        }
        return true
    }

    private func scrollToTop() {
        guard let scrollView = enclosingScrollView else { return }
        let clipView = scrollView.contentView
        guard clipView.bounds.origin != .zero else { return }
        clipView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(clipView)
    }

    private func restoreScrollOrigin(_ origin: NSPoint) {
        guard let scrollView = enclosingScrollView else { return }
        let clipView = scrollView.contentView
        let maxY = max(0, bounds.height - clipView.bounds.height)
        let clampedOrigin = NSPoint(x: 0, y: min(max(0, origin.y), maxY))
        guard clipView.bounds.origin != clampedOrigin else { return }
        clipView.scroll(to: clampedOrigin)
        scrollView.reflectScrolledClipView(clipView)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyDisplayAttributes(font: displayFont)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowKeyStatus()
        // Event-driven first responder handoff: when SwiftUI mounts this text view into
        // the panel, consume the panel's one-shot focus request set by `focusSourceInput()`.
        guard let panel = window as? PopupPanel else { return }
        panel.onSwapLanguagesShortcut = { [weak self] event in
            self?.handleSwapLanguagesShortcut(event) ?? false
        }
        panel.consumePendingSourceInputFocus(into: self)
    }

    /// Tracks whether the hosting panel is the key window, so SwiftUI can dim the
    /// shortcut hints when keystrokes would go to another app instead.
    private func observeWindowKeyStatus() {
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else {
            onWindowKeyChange?(false)
            return
        }
        center.addObserver(
            self,
            selector: #selector(reportWindowKeyStatus),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(reportWindowKeyStatus),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
        // Async so the initial report doesn't mutate SwiftUI state mid view update
        Task { @MainActor [weak self] in
            self?.reportWindowKeyStatus()
        }
    }

    @objc private func reportWindowKeyStatus() {
        onWindowKeyChange?(window?.isKeyWindow ?? false)
    }

    private func handleSwapLanguagesShortcut(_ event: NSEvent) -> Bool {
        guard !hasMarkedText(), SwapLanguagesShortcut.matches(event) else { return false }
        if !event.isARepeat {
            onSwapLanguages?()
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let isReturnKey = event.keyCode == 36 || event.keyCode == 76
        let hasShift = event.modifierFlags.contains(.shift)
        let hasCommand = event.modifierFlags.contains(.command)

        // During IME composition (e.g. Chinese Pinyin), Enter should first commit marked text.
        // Only handle Return shortcuts when composition has ended.
        if isReturnKey, hasCommand, !hasShift, !hasMarkedText() {
            guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            onCopyAndClose?()
            return
        }

        if isReturnKey, !hasCommand, !hasShift, !hasMarkedText() {
            guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            onSubmit?()
            return
        }

        super.keyDown(with: event)
    }

    private func mergedTypingAttributes() -> [NSAttributedString.Key: Any] {
        var attributes = typingAttributes
        attributes[.font] = displayFont
        attributes[.foregroundColor] = NSColor.labelColor
        attributes[.paragraphStyle] = displayParagraphStyle
        return attributes
    }

    private func applyDisplayAttributesToTextStorage() {
        guard let textStorage else { return }
        let range = NSRange(location: 0, length: textStorage.length)
        textStorage.beginEditing()
        if range.length > 0 {
            textStorage.addAttributes(
                [
                    .font: displayFont,
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: displayParagraphStyle,
                ],
                range: range
            )
        }
        textStorage.endEditing()
    }

    func refreshDisplay() {
        if let textContainer, let layoutManager {
            layoutManager.ensureLayout(for: textContainer)
        }
        needsDisplay = true
        setNeedsDisplay(bounds)
        enclosingScrollView?.contentView.needsDisplay = true
        enclosingScrollView?.needsDisplay = true
    }

    func measuredContentHeight() -> CGFloat {
        guard let textContainer, let layoutManager else {
            return ceil(displayFont.lineHeight)
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedHeight = layoutManager.usedRect(for: textContainer).height
        return ceil(max(displayFont.lineHeight, usedHeight))
    }
}
