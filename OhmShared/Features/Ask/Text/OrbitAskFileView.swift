import Observation
import OhmCore
import SwiftUI
import UniformTypeIdentifiers

/// Fetches a file linked from a paired Mac's reply, reporting progress, supporting cancellation,
/// and handing the finished local copy to the platform's previewer.
@Observable
@MainActor
final class OrbitAskFileOpener {
    // MARK: - Types

    enum State: Equatable {
        case idle
        case loading(link: ChatFileLink, received: Int, total: Int, macName: String?, fromRow: Bool)

        var loadingLink: ChatFileLink? {
            if case .loading(let link, _, _, _, _) = self { link } else { nil }
        }

        var isInlineLoading: Bool {
            if case .loading(_, _, _, _, let fromRow) = self { !fromRow } else { false }
        }
    }

    // MARK: - Variables

    private(set) var state = State.idle
    @ObservationIgnored var present: ((URL, ChatFileLink) -> Void)?
    @ObservationIgnored var onFailure: ((String) -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var activeID: UUID?

    // MARK: - Actions

    func isLoading(_ link: ChatFileLink) -> Bool {
        state.loadingLink == link
    }

    func open(_ link: ChatFileLink, from host: OrbitAskHostFiles, fromRow: Bool) {
        cancel()
        let requestID = UUID()
        activeID = requestID
        state = .loading(link: link, received: 0, total: 0, macName: host.macName, fromRow: fromRow)
        task = Task { [weak self] in
            defer {
                if self?.activeID == requestID {
                    self?.task = nil
                    self?.activeID = nil
                    self?.state = .idle
                }
            }
            if !host.isReachable, let kept = await host.kept(link.path, pixels: nil) {
                guard !Task.isCancelled, self?.activeID == requestID else { return }
                self?.present?(kept, link)
                return
            }
            let answer = await host.file(link.path, pixels: nil) { [weak self] received, total in
                Task { @MainActor [weak self] in
                    guard let self, self.activeID == requestID, !Task.isCancelled else { return }
                    self.state = .loading(
                        link: link, received: received, total: total, macName: host.macName, fromRow: fromRow)
                }
            }
            guard !Task.isCancelled, self?.activeID == requestID else { return }
            switch answer {
            case .file(let url):
                self?.present?(url, link)
            case .away:
                let message =
                    host.macName.map { String(localized: "\($0) is offline. Try again when it connects.") }
                    ?? String(localized: "Your Mac is offline. Try again when it connects.")
                self?.onFailure?(message)
            case .refused:
                self?.onFailure?(
                    String(localized: "Couldn’t open “\(link.filename)”. It may have been moved or removed."))
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        activeID = nil
        state = .idle
    }
}

extension EnvironmentValues {
    @Entry var orbitAskFileOpener: OrbitAskFileOpener?
}

/// Compact native row for a standalone file link in a reply (icon, name, size, progress, cancel).
struct OrbitAskFileRow: View {
    // MARK: - Variables

    let title: String
    let link: ChatFileLink

    @Environment(\.orbitAskHostFiles) private var hostFiles
    @Environment(\.orbitAskFileOpener) private var opener
    @State private var cachedSize: Int64?

    private var loadingProgress: (received: Int, total: Int)? {
        guard let opener,
            case .loading(let loadingLink, let received, let total, _, _) = opener.state,
            loadingLink == link
        else { return nil }
        return (received, total)
    }

    private var symbol: String {
        guard let type = UTType(filenameExtension: (link.filename as NSString).pathExtension) else {
            return "doc"
        }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .spreadsheet) || type.conforms(to: .commaSeparatedText) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audiovisualContent) { return "play.rectangle" }
        return "doc"
    }

    private var subtitle: String? {
        if let progress = loadingProgress {
            return Self.progressLabel(received: progress.received, total: progress.total)
        }
        var parts: [String] = []
        if let cachedSize {
            parts.append(ByteCountFormatter.string(fromByteCount: cachedSize, countStyle: .file))
        } else if !link.filename.isEmpty, link.filename != title {
            parts.append(link.filename)
        }
        if let page = link.page, link.isPDF {
            parts.append(String(localized: "Page \(page)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Body

    var body: some View {
        let isLoading = loadingProgress != nil
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title.isEmpty ? link.filename : title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let progress = loadingProgress, progress.total > 0 {
                    ProgressView(value: Double(progress.received), total: Double(progress.total))
                        .controlSize(.small)
                }
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isLoading {
                Button("Cancel", systemImage: "xmark.circle.fill") {
                    opener?.cancel()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Circle())
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            guard !isLoading, let opener, let hostFiles else { return }
            opener.open(link, from: hostFiles, fromRow: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .task(id: hostFiles) {
            guard let kept = await hostFiles?.kept(link.path, pixels: nil) else { return }
            let size =
                (try? FileManager.default.attributesOfItem(atPath: kept.path(percentEncoded: false))[.size])
                as? Int64
            cachedSize = size
        }
    }

    // MARK: - Actions

    static func progressLabel(received: Int, total: Int) -> String {
        guard total > 0 else { return String(localized: "Loading…") }
        let got = ByteCountFormatter.string(fromByteCount: Int64(received), countStyle: .file)
        let whole = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        return String(localized: "\(got) of \(whole)")
    }
}

/// Compact floating progress bar shown while an inline file link is downloading from a paired Mac.
struct OrbitAskFileProgressBar: View {
    // MARK: - Variables

    let opener: OrbitAskFileOpener

    // MARK: - Body

    var body: some View {
        if case .loading(let link, let received, let total, _, let fromRow) = opener.state, !fromRow {
            HStack(spacing: 10) {
                Image(systemName: link.isPDF ? "doc.richtext" : "doc")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: link.filename)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if total > 0 {
                        ProgressView(value: Double(received), total: Double(total))
                            .controlSize(.small)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(verbatim: OrbitAskFileRow.progressLabel(received: received, total: total))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel", systemImage: "xmark.circle.fill") {
                    opener.cancel()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Circle())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 420)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.5)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(.opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale))))
        }
    }
}
