import Foundation
import OhmAgentRuntime
import OhmPageProbe
import PDFKit

/// Ohm's own menus, lists and documents, for an agent.
extension OhmOhmBrowserBridge {
    // MARK: - Types

    private struct ListedPage: Encodable {
        let title: String
        let url: String
        let space: String
        var tabID: UUID?
        var kind: String?
        var visitedAt: Date?
        var visits: Int?
    }

    private struct ListedDownload: Encodable {
        let id: UUID
        let file: String
        let path: String?
        let state: String
        let bytes: Int64
        let startedAt: Date
        let problem: String?
    }

    // MARK: - Static Variables

    /// Commands an agent has no use for: private windows are out of its reach, and the rest ask the person to pick a
    /// file, which `browser_open` and `browser_screenshot` take as an argument.
    private static let leftOut: Set<ShortcutCommand.Kinds> = [
        .newPrivateWindow, .openPageInPrivateWindow, .openFile, .exportPDF, .saveWebArchive,
    ]
    private static let settings = AgentMenuCommand(name: "settings", title: String(localized: "Open Settings"))

    // MARK: - Actions - Commands

    func menuCommands(tabID: UUID?) async throws -> [AgentMenuCommand] {
        let actions = try await windowActions(showing: tabID)
        var commands = ShortcutCommand.all.compactMap { command -> AgentMenuCommand? in
            guard !Self.leftOut.contains(command.kind), actions.canPerform(command) else { return nil }
            return AgentMenuCommand(
                name: command.name,
                title: String(localized: actions.menuTitle(of: command) ?? command.menuTitle ?? command.title),
                isOn: actions.isOn(command),
                isDestructive: command.name.hasPrefix("clear") || command.name.hasPrefix("close"))
        }
        if let media = media(in: actions) {
            commands.append(
                AgentMenuCommand(name: "muteTab", title: String(localized: "Mute Tab"), isOn: media.session.isMuted))
        }
        return commands + [Self.settings]
    }

    func runMenuCommand(_ name: String, tabID: UUID?) async throws {
        let actions = try await windowActions(showing: tabID)
        if name == Self.settings.name, let window = actions.targetWindowID {
            application.openSettings(in: window)
        } else if name == "muteTab", let media = media(in: actions) {
            actions.pages.setMuted(!media.session.isMuted, matching: media.tab)
        } else {
            let isTranslating = actions.shownPage?.translation.phase == .offered
            guard let command = ShortcutCommand.all.first(where: { $0.name == name }),
                actions.performFromPalette(command)
            else { throw BrowserBridgeError.unsupportedAction(name) }
            if command == .toggleTranslationToolbar, isTranslating { try await finishTranslating(actions.shownPage) }
        }
    }

    /// Waits for the page's translation, which macOS may first have to get a language for.
    private func finishTranslating(_ page: BrowserPage?) async throws {
        guard let translation = page?.translation, translation.isWorking else {
            guard let translation = page?.translation else { return }
            if let problem = translation.problem { throw BrowserBridgeError.scriptError(problem.message) }
            guard translation.phase == .translated else {
                throw BrowserBridgeError.scriptError(
                    "The translation stopped before it was done, so the page shows its own language.")
            }
            return
        }
        @MainActor final class OnceFlag { var value = false }
        let deadline = ContinuousClock.now + .seconds(300)
        while translation.isWorking && .now < deadline && !Task.isCancelled {
            let remaining = deadline - .now
            guard remaining > .zero else { break }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let finished = OnceFlag()
                    var timer: Task<Void, Never>?
                    let finish: @MainActor () -> Void = {
                        guard !finished.value else { return }
                        finished.value = true
                        timer?.cancel()
                        continuation.resume()
                    }
                    timer = Task { @MainActor in
                        try? await Task.sleep(for: remaining)
                        finish()
                    }
                    _ = withObservationTracking {
                        translation.isWorking
                    } onChange: {
                        Task { @MainActor in finish() }
                    }
                    if !translation.isWorking { finish() }
                }
            } onCancel: {
                // Observation or timer ends promptly; outer loop exits on cancellation.
            }
        }
        if let problem = translation.problem { throw BrowserBridgeError.scriptError(problem.message) }
        guard translation.phase == .translated else {
            throw BrowserBridgeError.scriptError(
                translation.isWorking
                    ? "The translation is still running. macOS may be getting the language."
                    : "The translation stopped before it was done, so the page shows its own language.")
        }
    }

    /// The commands of the window that shows `tabID`, brought forward there, or of the front window.
    private func windowActions(showing tabID: UUID?) async throws -> BrowserCommandActions {
        if let tabID, await activeTabID() != tabID, !(await focusTab(id: tabID)) {
            throw BrowserBridgeError.tabNotFound(tabID)
        }
        guard let window = normalWindowModels().first else { throw BrowserBridgeError.noActiveTab }
        return BrowserCommandActions(
            browser: window.browser, pages: window.pages, chrome: window.chrome, windows: nil,
            spaceAccess: application.spaceAccess, targetWindowID: window.id)
    }

    private func media(in actions: BrowserCommandActions) -> (
        tab: BrowserTabRuntimeAssignment, session: BrowserMediaSessionSnapshot
    )? {
        guard let tab = actions.browser.shownTabAssignment, let session = actions.pages.mediaSession(matching: tab)
        else { return nil }
        return (tab, session)
    }

    // MARK: - Actions - Lists

    private nonisolated(unsafe) static let listEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    func library(_ list: String, matching query: String, offset: Int, limit: Int) async throws -> String {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        func matches(_ text: String) -> Bool { words.allSatisfy(text.lowercased().contains) }
        func answer(_ items: some Collection<some Encodable>) throws -> String {
            let shown = String(
                decoding: try Self.listEncoder.encode(Array(items.dropFirst(offset).prefix(limit))), as: UTF8.self)
            let next = offset + limit < items.count ? ",\"nextOffset\":\(offset + limit)" : ""
            return "{\"items\":\(shown),\"total\":\(items.count)\(next)}"
        }
        let open = spaces()
        switch list {
        case "history":
            // A Sub-Space shares its group's history.
            var seen: Set<UUID> = []
            return try answer(
                open.flatMap { space in
                    space.groupHistory.filter { seen.insert($0.id).inserted && matches($0.title + " " + $0.url) }.map {
                        ListedPage(
                            title: $0.title, url: $0.url, space: space.settings.name, visitedAt: $0.lastVisitedAt,
                            visits: $0.visitCount)
                    }
                }.sorted { ($0.visitedAt ?? .distantPast) > ($1.visitedAt ?? .distantPast) })
        case "saved":
            return try answer(
                open.flatMap { space in
                    space.tabs.models.filter {
                        ($0.placement == .pinned || $0.placement == .saved)
                            && matches($0.displayTitle + " " + ($0.url ?? ""))
                    }.map {
                        ListedPage(
                            title: $0.displayTitle, url: $0.url ?? "", space: space.settings.name, tabID: $0.id,
                            kind: $0.placement == .pinned ? "pinned" : "saved")
                    }
                })
        case "downloads":
            let profiles = Set(open.map(\.profileID))
            return try answer(
                application.pages.downloadCenter.items.filter {
                    profiles.contains($0.profileID) && matches($0.filename)
                }
                .sorted { $0.createdAt > $1.createdAt }.map {
                    ListedDownload(
                        id: $0.id, file: $0.filename, path: $0.destination, state: $0.phase.name,
                        bytes: $0.telemetry.bytesReceived, startedAt: $0.createdAt, problem: $0.message)
                })
        default: throw BrowserBridgeError.unsupportedAction("list \(list)")
        }
    }

    // MARK: - Actions - Documents

    func savePDF(tabID: UUID) async throws -> URL {
        let page = try page(tabID, reading: true)
        await settle(page)
        let shown = try await page.shownPDFDocument(running: probe(page, timeout: .seconds(120)).page.runProbe)
        let data = if let shown { shown } else { try await page.pdfData() }
        let name = page.live.suggestedFilename(pathExtension: "pdf") as NSString
        let folder = try FileManager.default.url(
            for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var file = folder.appending(path: name as String)
        var number = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appending(path: "\(name.deletingPathExtension) \(number).pdf")
            number += 1
        }
        try data.write(to: file, options: .withoutOverwriting)
        return file
    }

    /// The text of the PDF `page` shows, from the page its address names on, or nil when it shows no PDF.
    func pdfText(of page: BrowserPage, options: AgentPageReadOptions) async throws -> AgentPageReadResult? {
        let scripts = probe(page, timeout: .seconds(120)).page
        guard let data = try await page.shownPDFDocument(running: scripts.runProbe),
            let document = PDFDocument(data: data)
        else { return nil }
        let first =
            options.fromTop ? 1 : BrowserFetchService.pdfPages(fragment: page.live.documentURL?.fragment)?.lowerBound
        let budget = max(options.maxChars ?? 14_000, 1)
        let end = options.end(ofReading: budget)
        guard
            let read = BrowserFetchService.extractPDFPages(
                data: data, pages: min(first ?? 1, document.pageCount)...document.pageCount,
                maxChars: end ?? .max)
        else { return nil }
        let rest = read.text.dropFirst(options.offset)
        let shown = rest.prefix(budget)
        return AgentPageReadResult(
            title: page.live.title, url: page.live.url ?? "", paragraphs: [String(shown)], links: [],
            nextOffset: read.truncated || shown.endIndex < rest.endIndex ? end : nil)
    }
}
