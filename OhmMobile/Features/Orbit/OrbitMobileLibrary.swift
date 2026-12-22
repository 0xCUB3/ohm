import SwiftUI

/// The Space's history, newest first and grouped by day.
struct OrbitMobileHistoryList: View {
    // MARK: - Types

    private struct Day: Identifiable {
        let id: Date
        let entries: [HistoryEntryState]
    }

    // MARK: - Static Variables

    private static let dayFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    // MARK: - Variables

    let model: MobileBrowserRootModel
    var query = ""

    private var days: [Day] {
        guard let space = model.browser.shownSpace, !model.selectedSpaceIsLocked else { return [] }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = space.groupHistory.filter { entry in
            URL(string: entry.url)?.webScheme != nil
                && (words.isEmpty || entry.title.localizedCaseInsensitiveContains(words)
                    || entry.url.localizedCaseInsensitiveContains(words))
        }
        return Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.lastVisitedAt) }
            .map { Day(id: $0.key, entries: $0.value) }
            .sorted { $0.id > $1.id }
    }

    // MARK: - Body

    var body: some View {
        let days = days
        List {
            ForEach(days) { day in
                Section {
                    ForEach(day.entries) { entry in
                        Button {
                            open(entry)
                        } label: {
                            OrbitMobileLibraryRow(title: entry.title, address: entry.url)
                        }
                        .tint(.primary)
                    }
                } header: {
                    Text(Self.dayFormatter.string(from: day.id))
                }
                .headerProminence(.increased)
            }
        }
        .overlay {
            if days.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    // MARK: - Actions

    private func open(_ entry: HistoryEntryState) {
        model.send(.close)
        model.open(entry.url, inNewTab: !model.opensInShownTab)
    }
}

/// The tabs the Space put away, most recent first.
struct OrbitMobileArchiveList: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var query = ""

    private var entries: [ArchivedTabState] {
        guard let space = model.browser.shownSpace, !model.selectedSpaceIsLocked else { return [] }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return space.archive.entries
            .filter {
                words.isEmpty || $0.tab.title.localizedCaseInsensitiveContains(words)
                    || $0.tab.url?.localizedCaseInsensitiveContains(words) == true
            }
            .sorted { $0.archivedAt > $1.archivedAt }
    }

    // MARK: - Body

    var body: some View {
        let entries = entries
        List(entries, id: \.tab.id) { entry in
            Button {
                restore(entry)
            } label: {
                OrbitMobileLibraryRow(
                    title: entry.tab.displayTitle, address: entry.tab.url ?? "")
            }
            .tint(.primary)
        }
        .overlay {
            if entries.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No Archived Tabs", systemImage: "archivebox")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    // MARK: - Actions

    private func restore(_ entry: ArchivedTabState) {
        guard let space = model.browser.shownSpace else { return }
        model.send(.close)
        guard model.browser.restoreArchivedTab(entry.tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return }
        model.activateSelectedTab()
    }
}

/// A list of the Space's pages in a sheet of its own, with search.
struct OrbitMobileLibrarySheet<Content: View>: View {
    // MARK: - Variables

    let title: LocalizedStringKey
    let prompt: LocalizedStringKey
    let dismiss: () -> Void
    @ViewBuilder let content: (String) -> Content

    @State private var query = ""

    // MARK: - Body

    var body: some View {
        NavigationStack {
            content(query)
                .navigationTitle(title)
                .searchable(text: $query, prompt: Text(prompt))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark", action: dismiss)
                    }
                }
        }
    }
}

/// A page by its title and address.
private struct OrbitMobileLibraryRow: View {
    // MARK: - Variables

    let title: String
    let address: String

    private var host: String? { OrbitMobileTokens.displayHost(for: URL(string: address)) }

    private var shownTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host ?? address : trimmed
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 16) {
            Text(verbatim: String((host ?? shownTitle).prefix(1)).uppercased())
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color(uiColor: .systemGray3), in: .rect(cornerRadius: 7))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: shownTitle)
                Text(verbatim: address)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
    }
}
