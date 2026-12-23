import SwiftUI

/// The sign-ins to choose from, those of the site that asks first.
struct AutofillPicker: View {
    // MARK: - Variables

    let hosts: [String]
    let load: @Sendable () async throws -> [AutofillVault.Choice]
    let take: (AutofillVault.Choice) -> Void
    let cancel: () -> Void
    @State private var choices: [AutofillVault.Choice]?
    @State private var search = ""

    // MARK: - Body

    var body: some View {
        NavigationStack {
            List {
                section(String(localized: "Suggested"), found.filter(isOfSite))
                section(String(localized: "All"), found.filter { !isOfSite($0) })
            }
            .overlay {
                if let choices, choices.isEmpty {
                    ContentUnavailableView("No Passwords", systemImage: "key.fill")
                } else if choices != nil, found.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .searchable(text: $search)
            .navigationTitle("Ohm")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
        .task { choices = (try? await load()) ?? [] }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func section(_ title: String, _ choices: [AutofillVault.Choice]) -> some View {
        if !choices.isEmpty {
            Section(title) {
                ForEach(choices, id: \.self) { choice in
                    Button { take(choice) } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text(verbatim: choice.sites.first ?? "")
                                Text(verbatim: choice.user).font(.subheadline).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: choice.kind == .passkey ? "person.badge.key.fill" : "key.fill")
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Actions

    private var found: [AutofillVault.Choice] {
        (choices ?? []).filter { choice in
            search.isEmpty || ([choice.user] + choice.sites).contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    /// Whether the choice was saved for the site, or for one it is part of.
    private func isOfSite(_ choice: AutofillVault.Choice) -> Bool {
        choice.sites.contains { site in
            hosts.contains { $0 == site || $0.hasSuffix(".\(site)") || site.hasSuffix(".\($0)") }
        }
    }
}
