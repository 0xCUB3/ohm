import AppKit

/// Mac presentation of extension prompts, alerts and opened tabs.
extension BrowserExtensions {
    // MARK: - Actions - Prompts

    /// Asks the person whether to add the extension an engine verified.
    func ask(_ asked: ExtensionInstallAsked) {
        let question = asked.question
        let alert = NSAlert()
        alert.messageText = String(localized: "Add “\(question.name.isEmpty ? question.extensionID : question.name)”?")
        alert.informativeText =
            question.permissions.isEmpty
            ? String(localized: "It doesn’t ask for any special access.")
            : String(localized: "It can:") + "\n" + question.permissions.map { "• \($0)" }.joined(separator: "\n")
        alert.icon = question.icon.flatMap(NSImage.init(data:))
        alert.addButton(withTitle: String(localized: "Add Extension"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if question.canWithholdSiteAccess {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = String(localized: "Only on websites I allow")
            alert.suppressionButton?.state = question.withholdsSiteAccess ? .on : .off
        }
        present(alert) { [weak self] accepted in
            self?.send(
                AnswerExtensionInstall(
                    promptID: asked.promptID, accepted: accepted,
                    withholdsSiteAccess: alert.suppressionButton?.state == .on && question.canWithholdSiteAccess,
                    copySpaceIDs: []))
        }
    }

    /// Asks the person about access an extension wants beyond what it had.
    func allowsMoreAccess(name: String, access: [String]) async -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(name)” wants more access")
        alert.informativeText = access.map { "• \($0)" }.joined(separator: "\n")
        alert.addButton(withTitle: String(localized: "Allow"))
        alert.addButton(withTitle: String(localized: "Don’t Allow"))
        return await withCheckedContinuation { continuation in
            present(alert) { continuation.resume(returning: $0) }
        }
    }

    /// Confirms removing the extension from `space`.
    func confirmRemoval(_ item: InstalledExtension, in space: SpaceModel) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(item.name)”?")
        alert.informativeText = String(localized: "Its settings and data are removed too.")
        alert.addButton(withTitle: String(localized: "Remove")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        present(alert) { [weak self] accepted in
            if accepted { self?.change(item, .remove, in: space) }
        }
    }

    func present(_ alert: NSAlert, answer: @escaping @MainActor (Bool) -> Void) {
        guard let window = windows().first?.presentationWindow else {
            return answer(alert.runModal() == .alertFirstButtonReturn)
        }
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { answer(response == .alertFirstButtonReturn) }
        }
    }

    // MARK: - Actions - Shortcuts

    func performShortcut(for event: NSEvent, page: BrowserPage) -> Bool {
        guard !page.isPrivateBrowsing, let engine = engine(of: page) else { return false }
        return places.first { $0.engine == engine }?.performShortcut(for: event, page: page) == true
    }

    // MARK: - Actions - Navigation

    func openInBrowser(_ url: URL) {
        guard let pool = windows().first, pool.browser.openNewTab(url: url) != nil else { return }
        pool.select()
        pool.presentationWindow?.makeKeyAndOrderFront(nil)
    }
}
