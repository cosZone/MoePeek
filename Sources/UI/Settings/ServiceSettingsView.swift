import Defaults
import SwiftUI

/// Settings view for translation providers combining enable/disable, drag-to-reorder
/// display order, and single-provider drill-down configuration in a 2-column-friendly layout.
struct ServiceSettingsView: View {
    let registry: TranslationProviderRegistry

    @Default(.enabledProviders) private var enabledProviders
    @Default(.providerOrder) private var providerOrder
    @Default(.onDemandProviderIDs) private var onDemandProviderIDs

    @State private var detailProviderID: String?
    @State private var showingAddSheet = false
    @State private var providerToDelete: (any TranslationProvider)?

    /// Enabled providers sorted by the user's preferred display order.
    private var orderedEnabledProviders: [any TranslationProvider] {
        let enabled = registry.providers.filter { enabledProviders.contains($0.id) }
        return TranslationProviderRegistry.sorted(enabled, by: providerOrder)
    }

    /// Disabled providers grouped by category, preserving registration order.
    private var availableProviderGroups: [(category: ProviderCategory, providers: [any TranslationProvider])] {
        registry.groupedProviders.compactMap { group in
            let remaining = group.providers.filter { !enabledProviders.contains($0.id) }
            guard !remaining.isEmpty else { return nil }
            return (category: group.category, providers: remaining)
        }
    }

    var body: some View {
        Group {
            if let id = detailProviderID,
               let provider = registry.provider(withID: id)
            {
                providerDetailView(provider)
            } else {
                providerOverview
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showingAddSheet) {
            AddCustomProviderSheet(registry: registry, selectedProviderID: $detailProviderID)
        }
        .alert(
            "Delete Provider",
            isPresented: Binding(
                get: { providerToDelete != nil },
                set: { if !$0 { providerToDelete = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { providerToDelete = nil }
            Button("Delete", role: .destructive) { deleteProvider() }
        } message: {
            if let provider = providerToDelete {
                Text("Are you sure you want to delete \"\(provider.displayName)\"? This will remove all its settings.")
            }
        }
    }

    // MARK: - Overview (Enabled Order + Available Providers)

    private var providerOverview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Services")
                        .font(.headline)
                    Text("Drag enabled services to reorder. Click any service to configure.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    showingAddSheet = true
                } label: {
                    Label("Add Custom Provider", systemImage: "plus")
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            List {
                Section("Enabled & Display Order") {
                    if orderedEnabledProviders.isEmpty {
                        Text("Enable a service below to start translating.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(orderedEnabledProviders, id: \.id) { provider in
                            providerRow(provider, showDragHandle: true)
                        }
                        .onMove { source, destination in
                            moveProviders(from: source, to: destination)
                        }
                    }
                }

                ForEach(availableProviderGroups, id: \.category) { group in
                    Section(group.category.displayName) {
                        ForEach(group.providers, id: \.id) { provider in
                            providerRow(provider, showDragHandle: false)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private func providerRow(
        _ provider: any TranslationProvider,
        showDragHandle: Bool
    ) -> some View {
        HStack(spacing: 10) {
            if showDragHandle {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .font(.callout)
            }

            Button {
                detailProviderID = provider.id
            } label: {
                HStack(spacing: 8) {
                    ProviderIconView(provider: provider, size: 18)

                    Text(provider.displayName)
                        .font(.body)
                        .lineLimit(1)

                    if showDragHandle, onDemandProviderIDs.contains(provider.id) {
                        Text("On demand")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.14)))
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: providerEnabledBinding(for: provider.id))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()

            Button {
                detailProviderID = provider.id
            } label: {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Configure"))
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Configure") {
                detailProviderID = provider.id
            }
            if provider.isDeletable {
                Divider()
                Button("Delete", role: .destructive) {
                    providerToDelete = provider
                }
            }
        }
    }

    // MARK: - Provider Detail

    @ViewBuilder
    private func providerDetailView(_ provider: any TranslationProvider) -> some View {
        VStack(spacing: 0) {
            // Top bar: Back to Services + Provider title + Enable toggle + optional Delete
            HStack(spacing: 10) {
                Button {
                    detailProviderID = nil
                } label: {
                    Label("Services", systemImage: "chevron.backward")
                }
                .buttonStyle(.borderless)

                Divider()
                    .frame(height: 16)

                ProviderIconView(provider: provider, size: 18)

                Text(provider.displayName)
                    .font(.headline)
                    .lineLimit(1)

                Spacer()

                if provider.isDeletable {
                    Button(role: .destructive) {
                        providerToDelete = provider
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help(String(localized: "Delete Provider"))
                }

                Toggle("Enabled", isOn: providerEnabledBinding(for: provider.id))
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Translate automatically")
                        .font(.headline)
                    Text("Starts this provider automatically for every new request. Turn it off to translate only from the result card.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("Translate automatically", isOn: providerAutoTranslateBinding(for: provider.id))
                    .labelsHidden()
            }
            .padding(16)

            Divider()

            ScrollView {
                provider.makeSettingsView()
                    .id(provider.id)
            }
            .scrollContentBackground(.hidden)
        }
        .onExitCommand {
            detailProviderID = nil
        }
    }

    // MARK: - Helpers & Pure Order Logic

    static func reorderedProviderIDs(
        currentOrderedIDs: [String],
        from source: IndexSet,
        to destination: Int
    ) -> [String] {
        var ids = currentOrderedIDs
        ids.move(fromOffsets: source, toOffset: destination)
        return ids
    }

    static func updatedProviderOrder(
        _ order: [String],
        providerID: String,
        isEnabled: Bool
    ) -> [String] {
        var updated = order
        if isEnabled {
            if !updated.contains(providerID) {
                updated.append(providerID)
            }
        } else {
            updated.removeAll { $0 == providerID }
        }
        return updated
    }

    private func moveProviders(from source: IndexSet, to destination: Int) {
        providerOrder = Self.reorderedProviderIDs(
            currentOrderedIDs: orderedEnabledProviders.map(\.id),
            from: source,
            to: destination
        )
    }

    private func providerEnabledBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { enabledProviders.contains(id) },
            set: { isEnabled in
                if isEnabled {
                    enabledProviders.insert(id)
                } else {
                    enabledProviders.remove(id)
                }
                providerOrder = Self.updatedProviderOrder(
                    providerOrder,
                    providerID: id,
                    isEnabled: isEnabled
                )
            }
        )
    }

    private func providerAutoTranslateBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !onDemandProviderIDs.contains(id) },
            set: { translatesAutomatically in
                if translatesAutomatically {
                    onDemandProviderIDs.remove(id)
                } else {
                    onDemandProviderIDs.insert(id)
                }
            }
        )
    }

    private func deleteProvider() {
        guard let provider = providerToDelete else { return }
        let deletedID = provider.id
        providerToDelete = nil
        if detailProviderID == deletedID {
            detailProviderID = nil
        }
        registry.removeCustomProvider(id: deletedID)
    }
}
