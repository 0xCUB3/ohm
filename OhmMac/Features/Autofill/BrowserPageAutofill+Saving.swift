import AppKit

// MARK: - Actions - Saving

extension BrowserPageAutofill {
    // MARK: - Static Variables

    private static let sheetWatchInterval = Duration.milliseconds(250)
    /// The one save question each window asks once the sheet it shows closes.
    private static var waitingQuestions: [ObjectIdentifier: Task<Void, Never>] = [:]

    // MARK: - Actions - Rules

    func store(saving candidate: BrowserCredentialSaveCandidate) -> BrowserStore? {
        store(savingFor: candidate.origin)
    }

    func store(savingFor site: CredentialOrigin) -> BrowserStore? {
        guard let page, let browser = page.linkDestinationHost.browser ?? page.host?.browser,
            !page.isSpaceLockedForVault, browser.offersToSaveCredentials(for: site, in: page.spaceID)
        else { return nil }
        return browser
    }

    // MARK: - Actions - Asking

    /// Asks as a sheet on the page's window, once any sheet it shows already
    /// has closed.
    func askToSave(
        _ question: SavePasswordQuestion, answer: @escaping @MainActor (SavePasswordQuestion.Answer) -> Void
    ) {
        guard let window = page?.nativeView.window else { return }
        guard window.attachedSheet == nil else { return wait(to: question, over: window) }
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message ?? ""
        let usernameField: NSTextField? =
            question.allowsEditingUsername
            ? {
                let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
                field.placeholderString = String(localized: "Username")
                alert.accessoryView = field
                return field
            }() : nil
        alert.addButton(withTitle: question.saveTitle)
        alert.addButton(withTitle: String(localized: "Not Now")).keyEquivalent = "\u{1b}"
        if question.offersNever { alert.addButton(withTitle: String(localized: "Never for This Website")) }
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn:
                answer(usernameField.map { .saveAs($0.stringValue) } ?? .save)
            case .alertThirdButtonReturn:
                answer(.never)
            default:
                answer(.notNow)
            }
        }
    }

    /// Holds `question` until `window` shows no sheet, in place of any other
    /// that waits there. It is then asked from the start, so a Space that
    /// locked or a site that may no longer save asks nothing.
    private func wait(to question: SavePasswordQuestion, over window: NSWindow) {
        let id = ObjectIdentifier(window)
        Self.waitingQuestions[id]?.cancel()
        Self.waitingQuestions[id] = Task { [weak self, weak window] in
            while self != nil, window?.attachedSheet != nil {
                do { try await Task.sleep(for: Self.sheetWatchInterval) } catch { return }
            }
            guard !Task.isCancelled else { return }
            Self.waitingQuestions[id] = nil
            guard let window, self?.page?.nativeView.window === window else { return }
            await question.askAgain?()
        }
    }
}
