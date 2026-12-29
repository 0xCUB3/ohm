import SwiftUI

struct MobileDownloadsView: View {
    // MARK: - Variables

    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let assignment: BrowserSpaceRuntimeAssignment
    let spaceAccess: BrowserSpaceAccessController

    @Environment(\.dismiss) private var dismiss

    private var space: SpaceModel? {
        browser.selectedUnlockedSpace(matching: assignment, accessController: spaceAccess)
    }

    private var downloads: [DownloadState] {
        guard let space else { return [] }
        return pages.downloadCenter.items(for: space.profileID)
    }

    private var hasClearableDownloads: Bool {
        downloads.contains { !$0.phase.isLive }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if downloads.isEmpty {
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                } else {
                    List(downloads) { item in
                        downloadRow(item)
                    }
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasClearableDownloads {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Clear") {
                            guard space != nil else { return }
                            for item in downloads where !item.phase.isLive {
                                pages.clearDownload(item.id)
                            }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .onChange(of: space == nil) { _, locked in
            if locked { dismiss() }
        }
    }

    // MARK: - Actions - Rows

    @ViewBuilder
    private func downloadRow(_ item: DownloadState) -> some View {
        let canOpen = item.phase.isComplete && item.destinationURL != nil
        HStack(spacing: 12) {
            if canOpen {
                Button {
                    guard space != nil else { return }
                    pages.openDownload(item.id, in: .quickLook)
                } label: {
                    downloadDetails(for: item)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                downloadDetails(for: item)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            trailingControls(for: item, canOpen: canOpen)
        }
        .contextMenu {
            if item.phase.canRetry {
                allowDownloadButton(for: item).labelStyle(.titleAndIcon)
            } else if canOpen {
                destinationMenuItems(for: item)
            }
        }
        .swipeActions {
            if !item.phase.isLive {
                Button("Remove", role: .destructive) {
                    guard space != nil else { return }
                    pages.clearDownload(item.id)
                }
            }
        }
    }

    private func downloadDetails(for item: DownloadState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.filename)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            if item.phase.isLive {
                if let progress = item.progressFraction {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                if let summary = liveSubtitle(for: item) {
                    Text(verbatim: summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text(verbatim: item.statusSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    @ViewBuilder
    private func trailingControls(for item: DownloadState, canOpen: Bool) -> some View {
        if item.phase.isLive {
            Button(role: .destructive) {
                guard space != nil else { return }
                pages.cancelDownload(item.id)
            } label: {
                Image(systemName: "xmark.circle")
                    .imageScale(.large)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Cancel Download")
        } else if item.phase.canRetry {
            allowDownloadButton(for: item)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .imageScale(.large)
                .frame(width: 32, height: 32)
        } else if canOpen {
            Menu {
                destinationMenuItems(for: item)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .imageScale(.large)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("More Actions")
        }
    }

    private func allowDownloadButton(for item: DownloadState) -> some View {
        Button("Allow Download", systemImage: "arrow.clockwise.circle.fill") {
            guard space != nil else { return }
            pages.downloadCenter.restart(item.id)
        }
    }

    @ViewBuilder
    private func destinationMenuItems(for item: DownloadState) -> some View {
        ForEach(MobileBrowserFilePresenter.downloadDestinations) { destination in
            Button {
                guard space != nil else { return }
                pages.openDownload(item.id, in: destination)
            } label: {
                Label(destination.title, systemImage: destination.symbol)
            }
        }
        .labelStyle(.titleAndIcon)
    }

    private func liveSubtitle(for item: DownloadState) -> String? {
        if item.phase.awaitsDecision, let title = item.phase.title {
            return String(localized: title)
        }
        return item.liveStatusSummary ?? item.phase.title.map { String(localized: $0) }
    }
}
