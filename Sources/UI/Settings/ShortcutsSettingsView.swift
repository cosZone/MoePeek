import KeyboardShortcuts
import SwiftUI

/// Settings view dedicated to global and popup-local keyboard shortcuts.
struct ShortcutsSettingsView: View {
    var body: some View {
        Form {
            Section("Keyboard Shortcuts") {
                GlobalShortcutRecorder("Smart Translation:", name: .smartTranslation)
                Text("Smart Translation has no default shortcut. It uses selected content first, then the clipboard snapshot captured before selection lookup, and opens manual input when both are empty.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                GlobalShortcutRecorder("Selection Translation:", name: .translateSelection)
                GlobalShortcutRecorder("Screenshot OCR:", name: .ocrScreenshot)
                GlobalShortcutRecorder("Silent OCR:", name: .silentOCR)
                GlobalShortcutRecorder("Manual Translation:", name: .inputTranslation)
                GlobalShortcutRecorder("Clipboard Translation:", name: .clipboardTranslation)

                LocalShortcutRecorder()
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
