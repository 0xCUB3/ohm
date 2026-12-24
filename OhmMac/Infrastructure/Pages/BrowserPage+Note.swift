import AppKit

/// A Markdown or text file a page shows, drawn to read and followed as others change it.
extension BrowserPage {
    // MARK: - Static Variables

    static let noteScript = ContentBridge.note.contentScript()

    nonisolated private static let maximumNoteBytes = 8_000_000

    // MARK: - Actions

    /// Reads what the note bridge of the page's main document posted. `evaluate` runs a script beside the bridge.
    func receiveNoteMessage(_ body: Any, evaluate: @escaping (String, [String: Any]) async throws -> Any?) {
        guard let message = body as? [String: Any], let file = pageEngine.currentURL, file.isFileURL else { return }
        if let link = (message["address"] as? String).flatMap(URL.init(string:)), link.isFileURL {
            open(link, inNewTab: message["inNewTab"] as? Bool == true)
        } else if message["kind"] as? String == "ready" {
            noteFollowing?.cancel()
            noteFollowing = Task { [weak self] in
                var shown: Date?
                while !Task.isCancelled, self?.pageEngine.currentURL?.path == file.path {
                    let changed =
                        try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
                    if let changed, changed != shown, let text = await Self.text(ofNote: file) {
                        let note = BrowserNoteHTML(text, of: file)
                        guard !Task.isCancelled,
                            (try? await evaluate(
                                "return globalThis.__ohmNote?.show(html, title);",
                                ["html": note.html, "title": note.title])) as? Bool == true
                        else { return }
                        shown = changed
                    } else if shown == nil {
                        _ = try? await evaluate("return globalThis.__ohmNote?.leave();", [:])
                        return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    @concurrent
    private static func text(ofNote file: URL) async -> String? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumNoteBytes else {
            return nil
        }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    /// Opens a file a note links to as a page when one shows it, and otherwise shows where it is.
    private func open(_ file: URL, inNewTab: Bool) {
        if !file.opensAsPage {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else if inNewTab {
            openModifiedLink(URLRequest(url: file), spaceID, false)
        } else {
            corePage.load(file)
        }
    }
}
