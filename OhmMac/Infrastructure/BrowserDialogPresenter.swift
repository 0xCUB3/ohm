import AppKit
import Foundation

// MARK: - Types

struct BrowserFileInputOptions {
    let allowsDirectories: Bool
    let allowsMultipleSelection: Bool
}

@MainActor
final class BrowserDialogPresenter {
    // MARK: - Variables

    /// The window a question attaches to as a sheet: the key or main window,
    /// or Ohm's frontmost window while Ohm is in the background, so a
    /// question waiting on the person never holds up the rest of Ohm, such
    /// as an agent answering a page's dialog.
    private var hostWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeKey && $0.sheetParent == nil }
    }

    // MARK: - Actions - Script dialogs

    func presentAlert(
        message: String,
        request: URLRequest,
        display: PromptDisplay? = nil,
        on window: NSWindow? = nil,
        dismissal: BrowserPromptDismissal? = nil,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        let alert = makeAlert(message: message, request: request)
        if let display { alert.messageText = display.title }
        alert.addButton(
            withTitle: display?.actions.first(where: \.isDefault)?.title ?? String(localized: PromptLabel.okay.text))
        present(alert, on: window, dismissal: dismissal) { _ in completion() }
    }

    func presentConfirm(
        message: String,
        request: URLRequest,
        display: PromptDisplay? = nil,
        on window: NSWindow? = nil,
        dismissal: BrowserPromptDismissal? = nil,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let alert = makeAlert(message: message, request: request)
        if let display { alert.messageText = display.title }
        alert.addButton(
            withTitle: display?.actions.first(where: \.isDefault)?.title ?? String(localized: PromptLabel.okay.text))
        alert.addButton(
            withTitle: display?.actions.first(where: \.answersEscape)?.title
                ?? String(localized: PromptLabel.cancel.text))
        present(alert, on: window, dismissal: dismissal) { completion($0 == .alertFirstButtonReturn) }
    }

    /// Pages no longer choose the wording of a beforeunload prompt, so the
    /// message names the site rather than repeating page-supplied text.
    func presentBeforeUnload(
        request: URLRequest,
        display: PromptDisplay? = nil,
        on window: NSWindow? = nil,
        dismissal: BrowserPromptDismissal? = nil,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = display?.title ?? String(localized: PromptLabel.leavePageQuestion.text)
        alert.informativeText =
            display?.paragraphs.first ?? PromptLabel.unsavedChanges.formatted(Self.sourceLabel(for: request))
        alert.alertStyle = .warning
        alert.addButton(
            withTitle: display?.actions.first(where: \.isDefault)?.title
                ?? String(localized: PromptLabel.leavePage.text))
        alert.addButton(
            withTitle: display?.actions.first(where: \.answersEscape)?.title
                ?? String(localized: PromptLabel.stayOnPage.text))
        present(alert, on: window, comesForward: true, dismissal: dismissal) {
            completion($0 == .alertFirstButtonReturn)
        }
    }

    func presentPrompt(
        message: String,
        defaultText: String?,
        request: URLRequest,
        display: PromptDisplay? = nil,
        on window: NSWindow? = nil,
        dismissal: BrowserPromptDismissal? = nil,
        completion: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        let alert = makeAlert(message: message, request: request)
        if let display { alert.messageText = display.title }
        let input = NSTextField(string: defaultText ?? "")
        input.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = input
        alert.addButton(
            withTitle: display?.actions.first(where: \.isDefault)?.title ?? String(localized: PromptLabel.okay.text))
        alert.addButton(
            withTitle: display?.actions.first(where: \.answersEscape)?.title
                ?? String(localized: PromptLabel.cancel.text))
        present(alert, on: window, dismissal: dismissal) { response in
            completion(response == .alertFirstButtonReturn ? input.stringValue : nil)
        }
    }

    /// The page's server as a dialog names it, which the core formats: its
    /// host, with the port only when it is not the scheme's default.
    static func sourceLabel(for request: URLRequest) -> String {
        guard let url = request.url, let host = url.host(), !host.isEmpty else {
            return ProductIdentity.name
        }
        guard let port = url.port else { return host }
        return AuthenticationSource.label(
            host: host, port: port, scheme: url.scheme, emptyHostLabel: ProductIdentity.name)
    }

    private func makeAlert(message: String, request: URLRequest) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: "\(Self.sourceLabel(for: request)) says")
        alert.informativeText = message
        alert.alertStyle = .informational
        return alert
    }

    // MARK: - Actions - Passkeys

    /// Says why Ohm can't answer a site's passkey request, and answers
    /// whether the person wants to import theirs.
    func presentPasskeyRefusal(_ refusal: PasskeyRefusal, site: String, on window: NSWindow) async -> Bool {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = refusal.title(site)
            alert.informativeText = refusal.message
            alert.icon = NSImage(systemSymbolName: "person.badge.key.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 40, weight: .regular))
            if refusal.offersImport { alert.addButton(withTitle: String(localized: "Import Passkey…")) }
            alert.addButton(withTitle: String(localized: PromptLabel.cancel.text)).keyEquivalent = "\u{1b}"
            present(alert, on: window) {
                continuation.resume(returning: refusal.offersImport && $0 == .alertFirstButtonReturn)
            }
        }
    }

    // MARK: - Actions - Files

    func presentFileInput(
        options: BrowserFileInputOptions,
        request: URLRequest,
        completion: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Files for \(Self.sourceLabel(for: request))")
        panel.canChooseFiles = true
        panel.canChooseDirectories = options.allowsDirectories
        panel.allowsMultipleSelection = options.allowsMultipleSelection
        panel.canCreateDirectories = false
        panel.resolvesAliases = true

        present(panel) { response in
            completion(response == .OK ? panel.urls : nil)
        }
    }

    /// Files the person chose that Ohm couldn't read. Only macOS denying
    /// access asks something of the person, whether to open the setting that
    /// allows it, so that one is an alert and any other failure is a notice.
    func presentFileAccessFailure(
        _ error: Error,
        request: URLRequest,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        let denied =
            (error as NSError).domain == NSCocoaErrorDomain
            && (error as NSError).code == CocoaError.fileReadNoPermission.rawValue
        guard denied else {
            let summary = String(localized: "Ohm couldn’t open the selected files.")
            BrowserNoticeCenter.shared.post(.failure("\(summary) \(error.localizedDescription)"))
            completion()
            return
        }
        let alert = makeAlert(
            message: error.localizedDescription + " "
                + String(
                    localized: "Allow Ohm in Privacy & Security > Files and Folders, then choose the files again."),
            request: request)
        alert.addButton(withTitle: String(localized: "Open Files and Folders Settings"))
        alert.addButton(withTitle: String(localized: "OK"))
        present(alert) { response in
            if response == .alertFirstButtonReturn, let url = BrowserSystemPermission.files.settingsURL {
                NSWorkspace.shared.open(url)
            }
            completion()
        }
    }

    // MARK: - Actions - Authentication

    func presentHTTPAuthentication(
        prompt: BrowserHTTPAuthenticationPrompt,
        spaceName: String,
        dismissal: BrowserPromptDismissal? = nil
    ) async -> BrowserHTTPAuthenticationPromptResponse? {
        let descriptor = prompt.descriptor
        let alert = NSAlert()
        alert.messageText = PromptLabel.signInSource.formatted(descriptor.source)
        alert.informativeText = authenticationMessage(
            prompt: prompt,
            spaceName: spaceName
        )
        alert.alertStyle = descriptor.isSecureTransport ? .informational : .warning

        let username = NSTextField(string: prompt.suggestedUsername ?? "")
        username.placeholderString = String(localized: PromptLabel.username.text)
        username.setAccessibilityLabel(String(localized: PromptLabel.username.text))
        let password = NSSecureTextField(string: "")
        password.placeholderString = String(localized: PromptLabel.password.text)
        password.setAccessibilityLabel(String(localized: PromptLabel.password.text))

        let savePassword = NSButton(
            checkboxWithTitle: String(localized: "Save in \(spaceName)"),
            target: nil,
            action: nil
        )
        savePassword.state = .on
        savePassword.setAccessibilityLabel(String(localized: "Save this sign-in in the \(spaceName) Space"))

        let accessoryHeight: CGFloat = prompt.allowsSaving ? 84 : 56
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: accessoryHeight))
        username.frame = NSRect(x: 0, y: accessoryHeight - 24, width: 280, height: 24)
        password.frame = NSRect(x: 0, y: accessoryHeight - 56, width: 280, height: 24)
        fields.addSubview(username)
        fields.addSubview(password)
        if prompt.allowsSaving {
            savePassword.frame = NSRect(x: 0, y: 0, width: 280, height: 20)
            fields.addSubview(savePassword)
        }
        alert.accessoryView = fields
        alert.addButton(withTitle: String(localized: PromptLabel.signIn.text))
        alert.addButton(withTitle: String(localized: PromptLabel.cancel.text))
        alert.window.initialFirstResponder = username

        return await withCheckedContinuation { continuation in
            present(alert, dismissal: dismissal) { response in
                guard response == .alertFirstButtonReturn else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(
                    returning: BrowserHTTPAuthenticationPromptResponse(
                        username: username.stringValue,
                        password: password.stringValue,
                        shouldSave: prompt.allowsSaving && savePassword.state == .on
                    )
                )
            }
        }
    }

    private func authenticationMessage(
        prompt: BrowserHTTPAuthenticationPrompt,
        spaceName: String
    ) -> String {
        let descriptor = prompt.descriptor
        var components: [String] = []
        if let realm = descriptor.realm, !realm.isEmpty {
            components.append(PromptLabel.realm.formatted(realm))
        }
        if prompt.allowsSaving {
            components.append(
                String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space. Ohm saves it only after the site accepts it."
                )
            )
        } else {
            components.append(
                String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space and cannot be saved because the connection is not protected by HTTPS."
                )
            )
        }
        if descriptor.previousFailureCount > 0 {
            components.append(String(localized: PromptLabel.credentialsRejected.text))
        }
        if !descriptor.isSecureTransport {
            components.append(String(localized: PromptLabel.insecureSignIn.text))
        }
        return components.joined(separator: "\n\n")
    }

    // MARK: - Actions - System permissions

    /// Explains the second, app-level permission boundary before leaving Ohm.
    /// The caller keeps the page's original request pending, then rechecks the
    /// system authorization after Ohm becomes active again.
    func recoverGeolocationSystemAuthorization() async {
        guard let settingsURL = BrowserSystemPermission.location.settingsURL else { return }
        await presentSystemPermissionRecovery(
            title: String(localized: "Location Access Is Off for Ohm"),
            message: String(
                localized:
                    "macOS is blocking Ohm from receiving a location, even when this site is allowed. Turn on Ohm in Privacy & Security > Location Services. This request will continue when you return."
            ),
            openButtonTitle: String(localized: "Open Location Settings"),
            settingsURL: settingsURL
        )
    }

    func recoverNotificationSystemAuthorization() async {
        guard let settingsURL = BrowserSystemPermission.notifications.settingsURL else { return }
        await presentSystemPermissionRecovery(
            title: String(localized: "Notifications Are Off for Ohm"),
            message: String(
                localized:
                    "macOS is blocking Ohm notifications, even when this site is allowed. Turn on Allow notifications for Ohm. This request will continue when you return."
            ),
            openButtonTitle: String(localized: "Open Notification Settings"),
            settingsURL: settingsURL
        )
    }

    private func presentSystemPermissionRecovery(
        title: String,
        message: String,
        openButtonTitle: String,
        settingsURL: URL
    ) async {
        let shouldOpen = await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.alertStyle = .warning
            alert.addButton(withTitle: openButtonTitle)
            alert.addButton(withTitle: String(localized: "Not Now"))
            present(alert) { response in
                continuation.resume(
                    returning: response == .alertFirstButtonReturn
                )
            }
        }
        guard shouldOpen, NSWorkspace.shared.open(settingsURL) else { return }
        await waitForApplicationReturn()
    }

    /// Waits for Ohm to step aside for System Settings, then to come back.
    private func waitForApplicationReturn() async {
        if NSApp.isActive {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didResignActiveNotification) {
                break
            }
        }
        if !NSApp.isActive {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                break
            }
        }
    }

    // MARK: - Actions - External applications

    /// Asks before Ohm leaves the browser for another application. Cancelling
    /// is not offered as a saved block, so Escape declines this one hand-off
    /// rather than silently muting the site for good.
    func presentExternalApplicationPermission(
        origin: SiteOrigin,
        destinationURL: URL,
        spaceName: String
    ) async -> BrowserExternalSchemePromptResponse {
        let scheme = destinationURL.scheme?.lowercased() ?? "link"
        return await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = String(localized: "Open this “\(scheme)” link in another app?")
            let destination = Self.externalDestinationLabel(for: destinationURL)
            alert.informativeText = String(
                localized:
                    "\(origin.host) wants to leave Ohm and open \(destination). The choice belongs only to the \(spaceName) Space and can be changed in Settings > Site Permissions."
            )
            alert.alertStyle = .informational
            alert.addButton(withTitle: String(localized: "Open"))
            alert.addButton(withTitle: String(localized: "Always Allow in \(spaceName)"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            present(alert) { response in
                switch response {
                case .alertFirstButtonReturn:
                    continuation.resume(returning: .open)
                case .alertSecondButtonReturn:
                    continuation.resume(returning: .openAndRemember)
                default:
                    continuation.resume(returning: .cancel)
                }
            }
        }
    }

    /// Shows enough of an external URL to judge it without pasting a whole
    /// tracker-laden query string into an alert.
    static func externalDestinationLabel(for url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        if let host = url.host(), !host.isEmpty {
            return "\(scheme)://\(host)"
        }
        let path = url.absoluteString.dropFirst(scheme.count + 1)
        let trimmed = path.prefix(while: { $0 != "?" })
        return trimmed.isEmpty ? url.absoluteString : "\(scheme):\(trimmed)"
    }

    // MARK: - Actions - Downloads

    func approveRiskyDownload(
        assessment: DownloadRiskAssessment,
        sourceURL: URL?,
        spaceName: String
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = String(localized: "Download “\(assessment.sanitizedFilename)”?")
            var paragraphs = assessment.reasons.map { String(localized: $0.message) }
            if let host = sourceURL?.host() {
                paragraphs.append(String(localized: "Source: \(host) · Space: \(spaceName)"))
            } else {
                paragraphs.append(String(localized: "Space: \(spaceName)"))
            }
            paragraphs.append(
                String(localized: "macOS will quarantine the completed file. Open it only if you trust its source."))
            alert.informativeText = paragraphs.joined(separator: "\n\n")
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "Download"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            present(alert) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn)
            }
        }
    }

    /// Whether to go on with a download the core judged dangerous, before its
    /// file has a place, or to keep one its engine warned about while it
    /// downloads: the core's reasons, the engine's warning, where it came from
    /// and the Space it belongs to.
    func approveDownload(
        _ asked: DownloadApprovalAsked, spaceName: String?, dismissal: BrowserPromptDismissal? = nil
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            let keeps = asked.warning != nil
            alert.messageText =
                keeps
                ? PromptLabel.keepQuestion.formatted(asked.filename)
                : PromptLabel.downloadQuestion.formatted(asked.filename)
            var paragraphs = asked.reasons.map { String(localized: $0.message) }
            if let warning = asked.warning { paragraphs.append(String(localized: warning.approvalMessage)) }
            switch (asked.sourceHost, spaceName) {
            case (let host?, let space?): paragraphs.append(PromptLabel.downloadSourceAndSpace.formatted(host, space))
            case (let host?, nil): paragraphs.append(String(localized: "Source: \(host)"))
            case (nil, let space?): paragraphs.append(PromptLabel.downloadSpace.formatted(space))
            case (nil, nil): break
            }
            if !keeps {
                paragraphs.append(
                    String(localized: PromptLabel.macQuarantine.text)
                )
            }
            alert.informativeText = paragraphs.joined(separator: "\n\n")
            alert.alertStyle = .warning
            if keeps {
                alert.addButton(withTitle: String(localized: PromptLabel.cancel.text))
                alert.addButton(withTitle: String(localized: PromptLabel.keepDownload.text))
            } else {
                alert.addButton(withTitle: String(localized: PromptLabel.download.text))
                alert.addButton(withTitle: String(localized: PromptLabel.cancel.text))
            }
            present(alert, dismissal: dismissal) { response in
                continuation.resume(
                    returning: response == (keeps ? .alertSecondButtonReturn : .alertFirstButtonReturn))
            }
        }
    }

    /// Whether `agent`, which macOS vouches for by its code signature, may use
    /// Ohm. The question names the program macOS verified, never what the
    /// agent says of itself, except for a general interpreter, whose approval
    /// covers the agent by the name it gives. Ohm comes forward, since the
    /// person is likely in the agent's terminal when it asks, and declining is
    /// the default. A `dismissal` closes the question unanswered.
    func approveAgent(
        _ agent: BrowserAgentPeer.Program, client: AgentClientInfo?, dismissal: BrowserPromptDismissal? = nil
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = String(localized: "Allow “\(agent.name)” to use Ohm?")
            // A signed program is known by its signer; an unsigned one only by
            // where it is.
            var lines =
                agent.signer.map { [String(localized: "Signed by \($0).")] }
                ?? [String(localized: "This program isn’t signed by a developer."), agent.path]
            if agent.isInterpreter, let named = client.map({ Self.shown($0.name) }), !named.isEmpty {
                lines.append(
                    String(
                        localized:
                            "\(agent.name) runs other programs. Allowing it lets any program it runs that calls itself “\(named)” use Ohm."
                    ))
            }
            lines.append(
                String(
                    localized:
                        "It can read and act on tabs and history in the Spaces you choose in Settings › Agents, and open windows. Every tab it uses shows its badge."
                ))
            alert.informativeText = lines.joined(separator: "\n\n")
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "Don’t Allow"))
            alert.addButton(withTitle: String(localized: "Allow"))
            if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
            present(alert, comesForward: true, dismissal: dismissal) { response in
                continuation.resume(returning: response == .alertSecondButtonReturn)
            }
        }
    }

    /// Whether the agent may remove every visit to an address from a Space's
    /// history. Keeping the history is the default, and Ohm comes forward,
    /// since the person is likely in the agent's terminal when it asks.
    func approveHistoryDeletion(_ deletion: BrowserAgentHistoryDeletion, dismissal: BrowserPromptDismissal? = nil)
        async -> Bool
    {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            let agent = Self.shown(deletion.agentName)
            let space = Self.shown(deletion.spaceName)
            alert.messageText = String(localized: "Let “\(agent)” delete history?")
            alert.informativeText = String(
                localized:
                    "It removes every visit to \(Self.shown(address: deletion.address)) from the \(space) Space’s history."
            )
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "Keep History"))
            alert.addButton(withTitle: String(localized: "Delete"))
            alert.buttons[1].hasDestructiveAction = true
            if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
            present(alert, comesForward: true, dismissal: dismissal) { response in
                continuation.resume(returning: response == .alertSecondButtonReturn)
            }
        }
    }

    /// Whether the agent may open a window, and whether it may again without
    /// asking until it disconnects. Not opening one is the default, and Ohm
    /// comes forward, since the person is likely in the agent's terminal when
    /// it asks.
    func approveWindow(_ opening: BrowserAgentWindowOpening, dismissal: BrowserPromptDismissal? = nil) async
        -> BrowserAgentAnswer
    {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = opening.kind.question(naming: Self.shown(opening.agentName))
            if let detail = opening.kind.detail(
                space: opening.spaceName.map { Self.shown($0) },
                address: opening.address.map { Self.shown(address: $0) })
            {
                alert.informativeText = detail
            }
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "Don’t Allow"))
            alert.addButton(withTitle: String(localized: "Allow"))
            alert.showsSuppressionButton = !opening.kind.asksEachTime
            alert.suppressionButton?.title = String(localized: "Don’t ask again until it disconnects")
            if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
            present(alert, comesForward: true, dismissal: dismissal) { [weak alert] response in
                guard response == .alertSecondButtonReturn else { return continuation.resume(returning: .declined) }
                let lasts = alert?.suppressionButton?.state == .on
                continuation.resume(returning: lasts ? .whileConnected : .once)
            }
        }
    }

    /// Whether the agent may do what it asks, this once (or on this site from
    /// now on when the action is undoable and the user checks the box).
    /// Refusing is the default, and Ohm comes forward, since the person is
    /// likely in the agent's terminal when it asks.
    func approveAction(_ action: BrowserAgentAction, dismissal: BrowserPromptDismissal? = nil) async -> Bool {
        await approveActionChoice(action, dismissal: dismissal).allows
    }

    func approveActionChoice(_ action: BrowserAgentAction, dismissal: BrowserPromptDismissal? = nil) async
        -> BrowserAgentAnswer
    {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = String(localized: "Let “\(Self.shown(action.agentName))” do this?")
            let site = Self.shown(address: action.site)
            let summary = Self.printable(action.summary).prefix(400)
            alert.informativeText = [String(summary), site]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "Don’t Allow"))
            alert.addButton(withTitle: String(localized: "Allow"))
            let canAlwaysAllow = action.isUndoable && !action.site.isEmpty && !site.isEmpty
            if canAlwaysAllow {
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = String(localized: "Always allow on \(site)")
            }
            if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
            present(alert, comesForward: true, dismissal: dismissal) { [weak alert] response in
                guard response == .alertSecondButtonReturn else {
                    return continuation.resume(returning: .declined)
                }
                let alwaysAllow = canAlwaysAllow && alert?.suppressionButton?.state == .on
                continuation.resume(returning: alwaysAllow ? .whileConnected : .once)
            }
        }
    }

    /// `name` as a question may show it: without control or formatting
    /// characters, such as the ones that reverse text, and at most 64
    /// characters.
    private static func shown(_ name: String) -> String {
        printable(name).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(64).description
    }

    /// `address` as a question may show it: without control or formatting
    /// characters, and at most 200 characters, cut in the middle.
    private static func shown(address: String) -> String {
        let kept = printable(address)
        guard kept.count > 200 else { return kept }
        return "\(kept.prefix(120))…\(kept.suffix(79))"
    }

    /// `text` without control or formatting characters.
    private static func printable(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: false
            default: true
            }
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// Whether to quit and stop the `count` downloads still in progress.
    func approveQuitWithDownloads(count: Int, dismissal: BrowserPromptDismissal? = nil) async -> Bool {
        await withCheckedContinuation { continuation in
            let alert = NSAlert()
            alert.messageText = String(localized: "Quit and cancel \(count) downloads in progress?")
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "Keep Browsing"))
            alert.addButton(withTitle: String(localized: "Quit"))
            present(alert, comesForward: true, dismissal: dismissal) { response in
                continuation.resume(returning: response == .alertSecondButtonReturn)
            }
        }
    }

    // MARK: - Actions - Presentation

    // A `dismissal` closes the sheet once its question no longer waits; the
    // sheet then answers as declined.

    /// Shows `alert` as a sheet on `preferred`, or the window Ohm hosts
    /// questions on, or on its own while Ohm has none. A question that holds
    /// up leaving a page or quitting `comesForward`: Ohm activates first,
    /// so a quit asked from outside it (the updater's relaunch, the Dock, a
    /// logout) never waits on a question the person cannot see.
    private func present(
        _ alert: NSAlert,
        on preferred: NSWindow? = nil,
        comesForward: Bool = false,
        dismissal: BrowserPromptDismissal? = nil,
        completion: @escaping @MainActor @Sendable (NSApplication.ModalResponse) -> Void
    ) {
        if comesForward, !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        guard let window = preferred ?? hostWindow else {
            dismissal?.attach { [weak alert] in
                guard let alert, alert.window.isVisible else { return }
                NSApp.stopModal(withCode: .cancel)
            }
            completion(alert.runModal())
            return
        }
        dismissal?.attach { [weak window, weak alert] in
            guard let window, let alert, alert.window.sheetParent === window else { return }
            window.endSheet(alert.window, returnCode: .cancel)
        }
        alert.beginSheetModal(for: window, completionHandler: completion)
    }

    private func present(
        _ panel: NSOpenPanel,
        completion: @escaping @MainActor @Sendable (NSApplication.ModalResponse) -> Void
    ) {
        guard let window = hostWindow else {
            completion(panel.runModal())
            return
        }
        panel.beginSheetModal(for: window, completionHandler: completion)
    }
}
