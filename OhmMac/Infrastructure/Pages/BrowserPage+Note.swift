import AppKit
import Darwin

/// A Markdown or text file a page shows, drawn to read and followed as others change it.
extension BrowserPage {
    // MARK: - Types

    private struct NoteStamp: Equatable {
        let modificationDate: Date?
        let fileSize: NSNumber?
        let fileNumber: NSNumber?

        static func read(path: String) -> NoteStamp? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            return NoteStamp(
                modificationDate: attributes[.modificationDate] as? Date,
                fileSize: attributes[.size] as? NSNumber,
                fileNumber: attributes[.systemFileNumber] as? NSNumber
            )
        }
    }

    /// Watches a note file and its parent directory with kernel vnode events so
    /// both in-place writes and atomic rename replacements wake the page with
    /// zero idle polling.
    final class NoteFileWatcher: @unchecked Sendable {
        // MARK: - Types

        /// Owns the dispatch sources separately so `NoteFileWatcher.deinit` can stop them on `queue`
        /// without escaping or retaining the deallocating outer instance.
        private final class State: @unchecked Sendable {
            private let fileURL: URL
            private let directoryURL: URL
            private let queue = DispatchQueue(label: "com.ohm.note-file-watcher", qos: .utility)
            private var fileSource: DispatchSourceFileSystemObject?
            private var directorySource: DispatchSourceFileSystemObject?
            private var stopped = false
            private let onChange: @Sendable () -> Void

            init(fileURL: URL, onChange: @escaping @Sendable () -> Void) {
                self.fileURL = fileURL
                self.directoryURL = fileURL.deletingLastPathComponent()
                self.onChange = onChange
            }

            func start() {
                queue.async { [weak self] in
                    guard let self, !self.stopped else { return }
                    self.installDirectorySourceIfNeeded()
                    self.installFileSourceIfNeeded()
                    // Re-check once after kernel watches are live so an edit during initial render is never missed.
                    self.onChange()
                }
            }

            func stop() {
                queue.async { [self] in
                    guard !stopped else { return }
                    stopped = true
                    fileSource?.cancel()
                    fileSource = nil
                    directorySource?.cancel()
                    directorySource = nil
                }
            }

            private func installDirectorySourceIfNeeded() {
                guard !stopped, directorySource == nil else { return }
                let fd = Darwin.open(directoryURL.path, O_EVTONLY)
                guard fd >= 0 else { return }
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .rename, .delete, .revoke],
                    queue: queue
                )
                source.setEventHandler { [weak self, weak source] in
                    guard let self, !self.stopped else { return }
                    if let flags = source?.data,
                        flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke)
                    {
                        self.directorySource?.cancel()
                        self.directorySource = nil
                        self.installDirectorySourceIfNeeded()
                    }
                    self.installFileSourceIfNeeded()
                    self.onChange()
                }
                source.setCancelHandler { close(fd) }
                directorySource = source
                source.resume()
            }

            private func installFileSourceIfNeeded() {
                guard !stopped, fileSource == nil else { return }
                let fd = Darwin.open(fileURL.path, O_EVTONLY)
                guard fd >= 0 else { return }
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .extend, .attrib, .rename, .delete, .link, .revoke],
                    queue: queue
                )
                source.setEventHandler { [weak self, weak source] in
                    guard let self, !self.stopped else { return }
                    if let flags = source?.data,
                        flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke)
                    {
                        self.fileSource?.cancel()
                        self.fileSource = nil
                        self.installFileSourceIfNeeded()
                    }
                    self.onChange()
                }
                source.setCancelHandler { close(fd) }
                fileSource = source
                source.resume()
            }
        }

        // MARK: - Variables

        private let state: State

        // MARK: - Initializers

        init(fileURL: URL, onChange: @escaping @Sendable () -> Void) {
            state = State(fileURL: fileURL, onChange: onChange)
            state.start()
        }

        deinit {
            state.stop()
        }

        // MARK: - Actions

        func stop() {
            state.stop()
        }
    }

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
                guard let self, self.pageEngine.currentURL?.path == file.path else { return }
                let (changes, continuation) = AsyncStream.makeStream(
                    of: Void.self, bufferingPolicy: .bufferingNewest(1))
                let watcher = NoteFileWatcher(fileURL: file) {
                    continuation.yield(())
                }
                continuation.onTermination = { _ in
                    watcher.stop()
                }
                defer {
                    continuation.finish()
                    watcher.stop()
                }

                var shown = NoteStamp.read(path: file.path)
                guard shown != nil, let initialText = await Self.text(ofNote: file) else {
                    _ = try? await evaluate("return globalThis.__ohmNote?.leave();", [:])
                    return
                }
                let initialNote = BrowserNoteHTML(initialText, of: file)
                guard !Task.isCancelled,
                    (try? await evaluate(
                        "return globalThis.__ohmNote?.show(html, title);",
                        ["html": initialNote.html, "title": initialNote.title])) as? Bool == true
                else { return }

                for await _ in changes {
                    guard !Task.isCancelled, self.pageEngine.currentURL?.path == file.path else { break }
                    guard let current = NoteStamp.read(path: file.path), current != shown else { continue }
                    guard let text = await Self.text(ofNote: file) else { continue }
                    let note = BrowserNoteHTML(text, of: file)
                    guard !Task.isCancelled,
                        (try? await evaluate(
                            "return globalThis.__ohmNote?.show(html, title);",
                            ["html": note.html, "title": note.title])) as? Bool == true
                    else { break }
                    shown = current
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
