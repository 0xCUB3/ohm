import SwiftUI

struct MobileDownloadsView: View {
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

    var body: some View {
        NavigationStack {
            Group {
                if downloads.isEmpty {
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle")
                } else {
                    List(downloads) { item in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.filename)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                if let status = item.phase.title {
                                    Text(status)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if item.phase == .finished {
                                Button("Open") {
                                    pages.openDownload(item.id, in: .quickLook)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else if item.phase.isTransferring {
                                Button("Cancel", role: .destructive) {
                                    pages.cancelDownload(item.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) {
                                pages.clearDownload(item.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
