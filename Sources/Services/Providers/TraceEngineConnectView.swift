import SwiftUI

/// Connect Trace button: shows the approval code while waiting, then hands over the address and key.
struct TraceEngineConnectView: View {
    let onConnect: @MainActor (TraceEngineConnector.Connection) -> Void

    @State private var connector: TraceEngineConnector

    init(
        connector: @autoclosure @escaping () -> TraceEngineConnector = TraceEngineConnector(),
        onConnect: @escaping @MainActor (TraceEngineConnector.Connection) -> Void
    ) {
        self._connector = State(initialValue: connector())
        self.onConnect = onConnect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    connector.connect(onConnect: onConnect)
                } label: {
                    Label("Connect Trace", systemImage: "link")
                }
                .disabled(connector.isConnecting)

                if connector.isConnecting {
                    ProgressView()
                        .controlSize(.small)
                    Button("Cancel") { connector.cancel() }
                }
            }

            switch connector.phase {
            case .idle:
                Text("Trace Engine asks you to approve MoePeek, then the address and key are filled in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .starting:
                Text("Looking for Trace Engine…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .waiting(let code):
                Text(verbatim: code)
                    .font(.system(.title2, design: .monospaced).bold())
                    .textSelection(.enabled)
                Text("Check that Trace Engine shows this code, then approve MoePeek there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .connected:
                Label("Connected to Trace Engine", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { connector.cancel() }
    }
}
