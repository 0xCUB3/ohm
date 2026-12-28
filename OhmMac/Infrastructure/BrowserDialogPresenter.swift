import AppKit
import Foundation

// MARK: - Types

struct BrowserFileInputOptions {
    let allowsDirectories: Bool
    let allowsMultipleSelection: Bool
}

@MainActor
final class BrowserDialogPresenter {
    // MARK: - Static Variables

    static var colorBehind: (NSWindow) -> NSColor? = { _ in nil }

    // MARK: - Variables

    /// Key or main window, or frontmost visible sheetless window while in the background.
    private var hostWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeKey && $0.sheetParent == nil }
    }

    // MARK: - Actions - Script dialogs

    func presentAlert(
        message: String, request: URLRequest, display: PromptDisplay? = nil, on window: NSWindow? = nil,
        dismissal: BrowserPromptDismissal? = nil, completion: @escaping @MainActor @Sendable () -> Void
    ) {
        let alert = makeScriptAlert(
            message: message, request: request, display: display,
            buttons: [Self.buttonTitle(display, default: true, fallback: .okay)])
        present(alert, on: window, dismissal: dismissal) { _ in completion() }
    }

    func presentConfirm(
        message: String, request: URLRequest, display: PromptDisplay? = nil, on window: NSWindow? = nil,
        dismissal: BrowserPromptDismissal? = nil, completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let alert = makeScriptAlert(
            message: message, request: request, display: display,
            buttons: [
                Self.buttonTitle(display, default: true, fallback: .okay),
                Self.buttonTitle(display, default: false, fallback: .cancel),
            ])
        present(alert, on: window, dismissal: dismissal) { completion($0 == .alertFirstButtonReturn) }
    }

    /// Names the site instead of repeating page-supplied text.
    func presentBeforeUnload(
        request: URLRequest, display: PromptDisplay? = nil, on window: NSWindow? = nil,
        dismissal: BrowserPromptDismissal? = nil, completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let alert = makeAlert(
            title: display?.title ?? String(localized: PromptLabel.leavePageQuestion.text),
            message: display?.paragraphs.first ?? PromptLabel.unsavedChanges.formatted(Self.sourceLabel(for: request)),
            style: .warning,
            buttons: [
                Self.buttonTitle(display, default: true, fallback: .leavePage),
                Self.buttonTitle(display, default: false, fallback: .stayOnPage),
            ])
        present(alert, on: window, comesForward: true, dismissal: dismissal) {
            completion($0 == .alertFirstButtonReturn)
        }
    }

    func presentPrompt(
        message: String, defaultText: String?, request: URLRequest, display: PromptDisplay? = nil,
        on window: NSWindow? = nil, dismissal: BrowserPromptDismissal? = nil,
        completion: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        let alert = makeScriptAlert(
            message: message, request: request, display: display,
            buttons: [
                Self.buttonTitle(display, default: true, fallback: .okay),
                Self.buttonTitle(display, default: false, fallback: .cancel),
            ])
        let input = NSTextField(string: defaultText ?? "")
        input.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = input
        present(alert, on: window, dismissal: dismissal) {
            completion($0 == .alertFirstButtonReturn ? input.stringValue : nil)
        }
    }

    /// Host plus port only when it differs from the scheme's default.
    static func sourceLabel(for request: URLRequest) -> String {
        guard let url = request.url, let host = url.host(), !host.isEmpty else { return ProductIdentity.name }
        guard let port = url.port else { return host }
        return AuthenticationSource.label(
            host: host, port: port, scheme: url.scheme, emptyHostLabel: ProductIdentity.name)
    }

    private static func buttonTitle(_ display: PromptDisplay?, default isDefault: Bool, fallback: PromptLabel) -> String
    {
        let matched =
            isDefault ? display?.actions.first(where: \.isDefault) : display?.actions.first(where: \.answersEscape)
        return matched?.title ?? String(localized: fallback.text)
    }

    private func makeScriptAlert(
        message: String, request: URLRequest, display: PromptDisplay?, buttons: [String]
    ) -> NSAlert {
        makeAlert(
            title: display?.title ?? String(localized: "\(Self.sourceLabel(for: request)) says"),
            message: message, buttons: buttons)
    }

    private func makeAlert(
        title: String, message: String = "", style: NSAlert.Style = .informational, buttons: [String]
    ) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        for title in buttons { alert.addButton(withTitle: title) }
        return alert
    }

    // MARK: - Actions - Passkeys

    func presentPasskeyRefusal(_ refusal: PasskeyRefusal, site: String, on window: NSWindow) async -> Bool {
        let alert = makeAlert(
            title: refusal.title(site), message: refusal.message, style: .warning,
            buttons: refusal.offersImport
                ? [String(localized: "Import Passkey…"), String(localized: PromptLabel.cancel.text)]
                : [String(localized: PromptLabel.cancel.text)])
        alert.icon = Self.passkeyIcon
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        let response = await run(alert, on: window)
        return refusal.offersImport && response == .alertFirstButtonReturn
    }

    /// Asks which of `accounts` signs in to `site`, the first one selected, and answers nil once cancelled.
    func presentPasskeyChoice(
        _ accounts: [PasskeyAccount], site: String, on window: NSWindow, dismissal: BrowserPromptDismissal
    ) async -> UUID? {
        let alert = makeAlert(
            title: String(localized: "Choose a Passkey for “\(site)”"),
            buttons: [String(localized: "Continue"), String(localized: PromptLabel.cancel.text)])
        alert.icon = Self.passkeyIcon
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        let list = PasskeyAccountList(accounts) { [weak alert] in alert?.buttons.first?.performClick(nil) }
        alert.accessoryView = list
        alert.window.initialFirstResponder = list.table
        let response = await run(alert, on: window, dismissal: dismissal)
        return response == .alertFirstButtonReturn ? list.selectedID : nil
    }

    private static var passkeyIcon: NSImage? {
        NSImage(systemSymbolName: "person.badge.key.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 40, weight: .regular))
    }

    // MARK: - Actions - Files

    func presentFileInput(
        options: BrowserFileInputOptions, request: URLRequest,
        completion: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Files for \(Self.sourceLabel(for: request))")
        panel.canChooseFiles = true
        panel.canChooseDirectories = options.allowsDirectories
        panel.allowsMultipleSelection = options.allowsMultipleSelection
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        present(panel) { completion($0 == .OK ? panel.urls : nil) }
    }

    /// Permission denials offer System Settings; all other read errors post a notice.
    func presentFileAccessFailure(
        _ error: Error, request: URLRequest, completion: @escaping @MainActor @Sendable () -> Void
    ) {
        guard Self.isPermissionDenied(error) else {
            let summary = String(localized: "Ohm couldn’t open the selected files.")
            BrowserNoticeCenter.shared.post(.failure("\(summary) \(error.localizedDescription)"))
            completion()
            return
        }
        let message =
            error.localizedDescription + " "
            + String(
                localized:
                    "Allow Ohm in System Settings > Privacy & Security > Files & Folders, then choose the files again."
            )
        let alert = makeScriptAlert(
            message: message, request: request, display: nil,
            buttons: [String(localized: "Open Files & Folders Settings"), String(localized: "OK")])
        present(alert) { response in
            if response == .alertFirstButtonReturn, let url = BrowserSystemSettingsPage.files {
                NSWorkspace.shared.open(url)
            }
            completion()
        }
    }

    private static func isPermissionDenied(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 8 {
            if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileReadNoPermission.rawValue {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EACCES) || nsError.code == Int(EPERM)) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    // MARK: - Actions - Authentication

    func presentHTTPAuthentication(
        prompt: BrowserHTTPAuthenticationPrompt, spaceName: String, dismissal: BrowserPromptDismissal? = nil
    ) async -> BrowserHTTPAuthenticationPromptResponse? {
        let descriptor = prompt.descriptor
        let alert = makeAlert(
            title: PromptLabel.signInSource.formatted(descriptor.source),
            message: authenticationMessage(prompt: prompt, spaceName: spaceName),
            style: descriptor.isSecureTransport ? .informational : .warning,
            buttons: [String(localized: PromptLabel.signIn.text), String(localized: PromptLabel.cancel.text)])

        let username = NSTextField(string: prompt.suggestedUsername ?? "")
        username.placeholderString = String(localized: PromptLabel.username.text)
        username.setAccessibilityLabel(String(localized: PromptLabel.username.text))
        let password = NSSecureTextField(string: "")
        password.placeholderString = String(localized: PromptLabel.password.text)
        password.setAccessibilityLabel(String(localized: PromptLabel.password.text))
        let savePassword = NSButton(
            checkboxWithTitle: String(localized: "Save in \(spaceName)"), target: nil, action: nil)
        savePassword.state = .on
        savePassword.setAccessibilityLabel(String(localized: "Save this sign-in in the \(spaceName) Space"))

        let height: CGFloat = prompt.allowsSaving ? 84 : 56
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: height))
        username.frame = NSRect(x: 0, y: height - 24, width: 280, height: 24)
        password.frame = NSRect(x: 0, y: height - 56, width: 280, height: 24)
        fields.addSubview(username)
        fields.addSubview(password)
        if prompt.allowsSaving {
            savePassword.frame = NSRect(x: 0, y: 0, width: 280, height: 20)
            fields.addSubview(savePassword)
        }
        alert.accessoryView = fields
        alert.window.initialFirstResponder = username

        guard await run(alert, dismissal: dismissal) == .alertFirstButtonReturn else { return nil }
        return BrowserHTTPAuthenticationPromptResponse(
            username: username.stringValue, password: password.stringValue,
            shouldSave: prompt.allowsSaving && savePassword.state == .on)
    }

    private func authenticationMessage(prompt: BrowserHTTPAuthenticationPrompt, spaceName: String) -> String {
        let descriptor = prompt.descriptor
        var parts: [String] = []
        if let realm = descriptor.realm, !realm.isEmpty { parts.append(PromptLabel.realm.formatted(realm)) }
        parts.append(
            prompt.allowsSaving
                ? String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space. Ohm saves it only after the site accepts it."
                )
                : String(
                    localized:
                        "This sign-in belongs only to the \(spaceName) Space and cannot be saved because the connection is not protected by HTTPS."
                ))
        if descriptor.previousFailureCount > 0 { parts.append(String(localized: PromptLabel.credentialsRejected.text)) }
        if !descriptor.isSecureTransport { parts.append(String(localized: PromptLabel.insecureSignIn.text)) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Actions - System permissions

    func recoverCapture(_ device: SitePermission, on window: NSWindow) async {
        let camera = device == .camera
        guard let url = camera ? BrowserSystemSettingsPage.camera : BrowserSystemSettingsPage.microphone else { return }
        await presentSystemPermissionRecovery(
            title: camera
                ? String(localized: "Camera Access Is Off for Ohm")
                : String(localized: "Microphone Access Is Off for Ohm"),
            message: String(localized: "Allow access in System Settings, then return to Ohm to continue."),
            openButtonTitle: String(localized: "Open System Settings"), settingsURL: url, window: window)
    }

    func recoverGeolocationSystemAuthorization() async {
        guard let url = BrowserSystemSettingsPage.location else { return }
        await presentSystemPermissionRecovery(
            title: String(localized: "Location Access Is Off for Ohm"),
            message: String(
                localized:
                    "macOS is blocking Ohm from receiving a location, even when this site is allowed. Turn on Ohm in Privacy & Security > Location Services. This request will continue when you return."
            ),
            openButtonTitle: String(localized: "Open Location Settings"), settingsURL: url)
    }

    func recoverNotificationSystemAuthorization() async {
        guard let url = BrowserSystemSettingsPage.notifications else { return }
        await presentSystemPermissionRecovery(
            title: String(localized: "Notifications Are Off for Ohm"),
            message: String(
                localized:
                    "macOS is blocking Ohm notifications, even when this site is allowed. Turn on Allow notifications for Ohm. This request will continue when you return."
            ),
            openButtonTitle: String(localized: "Open Notification Settings"), settingsURL: url)
    }

    private func presentSystemPermissionRecovery(
        title: String, message: String, openButtonTitle: String, settingsURL: URL, window: NSWindow? = nil
    ) async {
        let alert = makeAlert(
            title: title, message: message, style: .warning,
            buttons: [openButtonTitle, String(localized: "Not Now")])
        guard await run(alert, on: window) == .alertFirstButtonReturn, NSWorkspace.shared.open(settingsURL) else {
            return
        }
        await waitForApplicationReturn()
    }

    private func waitForApplicationReturn() async {
        if NSApp.isActive {
            let resigned = await waitForNotification(NSApplication.didResignActiveNotification, timeout: .seconds(2))
            guard resigned else { return }
        }
        if !NSApp.isActive {
            _ = await waitForNotification(NSApplication.didBecomeActiveNotification, timeout: nil)
        }
    }

    private func waitForNotification(_ name: Notification.Name, timeout: Duration?) async -> Bool {
        await withCheckedContinuation { continuation in
            var done = false
            var observer: NSObjectProtocol?
            var timer: Task<Void, Never>?
            let finish: @MainActor (Bool) -> Void = { matched in
                guard !done else { return }
                done = true
                timer?.cancel()
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                continuation.resume(returning: matched)
            }
            observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { finish(true) }
            }
            if let timeout {
                timer = Task { @MainActor in
                    try? await Task.sleep(for: timeout)
                    finish(false)
                }
            }
        }
    }

    // MARK: - Actions - External applications

    func presentExternalApplicationPermission(
        origin: SiteOrigin, destinationURL: URL, spaceName: String
    ) async -> BrowserExternalSchemePromptResponse {
        let scheme = destinationURL.scheme?.lowercased() ?? "link"
        let destination = Self.externalDestinationLabel(for: destinationURL)
        guard NSWorkspace.shared.urlForApplication(toOpen: destinationURL) != nil else {
            let alert = makeAlert(
                title: String(localized: "No app on this Mac opens “\(scheme)” links."),
                message: String(localized: "\(origin.host) wants to open \(destination)."), style: .warning,
                buttons: [String(localized: "OK")])
            present(alert) { _ in }
            return .cancel
        }
        let alert = makeAlert(
            title: String(localized: "Open this “\(scheme)” link in another app?"),
            message: String(
                localized:
                    "\(origin.host) wants to leave Ohm and open \(destination). The choice belongs only to the \(spaceName) Space and can be changed in Settings > Site Permissions."
            ),
            buttons: [
                String(localized: "Open"), String(localized: "Always Allow in \(spaceName)"),
                String(localized: "Cancel"),
            ])
        return switch await run(alert) {
        case .alertFirstButtonReturn: .open
        case .alertSecondButtonReturn: .openAndRemember
        default: .cancel
        }
    }

    /// Strips query strings so tracker-laden links stay readable in alerts.
    static func externalDestinationLabel(for url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        if let host = url.host(), !host.isEmpty { return "\(scheme)://\(host)" }
        let trimmed = url.absoluteString.dropFirst(scheme.count + 1).prefix { $0 != "?" }
        return trimmed.isEmpty ? url.absoluteString : "\(scheme):\(trimmed)"
    }

    // MARK: - Actions - Downloads

    func approveRiskyDownload(
        assessment: DownloadRiskAssessment, sourceURL: URL?, spaceName: String
    ) async -> Bool {
        var paragraphs = assessment.reasons.map { String(localized: $0.message) }
        paragraphs.append(
            sourceURL?.host().map { String(localized: "Source: \($0) · Space: \(spaceName)") }
                ?? String(localized: "Space: \(spaceName)"))
        paragraphs.append(
            String(localized: "macOS will quarantine the completed file. Open it only if you trust its source."))
        let alert = makeAlert(
            title: String(localized: "Download “\(assessment.sanitizedFilename)”?"),
            message: paragraphs.joined(separator: "\n\n"), style: .warning,
            buttons: [String(localized: "Download"), String(localized: "Cancel")])
        return await run(alert) == .alertFirstButtonReturn
    }

    func approveDownload(
        _ asked: DownloadApprovalAsked, spaceName: String?, dismissal: BrowserPromptDismissal? = nil
    ) async -> Bool {
        let keeps = asked.warning != nil
        var paragraphs = asked.reasons.map { String(localized: $0.message) }
        if let warning = asked.warning { paragraphs.append(String(localized: warning.approvalMessage)) }
        switch (asked.sourceHost, spaceName) {
        case (let host?, let space?): paragraphs.append(PromptLabel.downloadSourceAndSpace.formatted(host, space))
        case (let host?, nil): paragraphs.append(String(localized: "Source: \(host)"))
        case (nil, let space?): paragraphs.append(PromptLabel.downloadSpace.formatted(space))
        case (nil, nil): break
        }
        if !keeps { paragraphs.append(String(localized: PromptLabel.macQuarantine.text)) }
        let alert = makeAlert(
            title: keeps
                ? PromptLabel.keepQuestion.formatted(asked.filename)
                : PromptLabel.downloadQuestion.formatted(asked.filename),
            message: paragraphs.joined(separator: "\n\n"), style: .warning,
            buttons: keeps
                ? [String(localized: PromptLabel.cancel.text), String(localized: PromptLabel.keepDownload.text)]
                : [String(localized: PromptLabel.download.text), String(localized: PromptLabel.cancel.text)])
        let response = await run(alert, dismissal: dismissal)
        return response == (keeps ? .alertSecondButtonReturn : .alertFirstButtonReturn)
    }

    /// Declining is the default, and Ohm activates because the caller may be in another app.
    func approve(_ action: BrowserAgentAction, dismissal: BrowserPromptDismissal? = nil) async -> BrowserAgentAnswer {
        let agent = Self.shown(action.agentName)
        let site = Self.shown(address: action.site)
        let summary = action.summary.split(separator: "\n").map { Self.printable(String($0)) }
            .joined(separator: "\n").prefix(2_200)
        let alert = makeAlert(
            title: action.isThePersons
                ? String(localized: "“\(agent)” needs you to sign in") : String(localized: "Let “\(agent)” do this?"),
            message: [String(summary), site].filter { !$0.isEmpty }.joined(separator: "\n\n"),
            style: .warning,
            buttons: [
                action.isThePersons ? String(localized: "Not Now") : String(localized: "Don’t Allow"),
                action.isThePersons ? String(localized: "Show Page") : String(localized: "Allow"),
            ])
        let canAlwaysAllow = action.isUndoable && !action.site.isEmpty && !site.isEmpty
        if canAlwaysAllow {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = String(localized: "Always allow on \(site)")
        }
        if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
        return await withCheckedContinuation { continuation in
            present(alert, comesForward: true, dismissal: dismissal) { [weak alert] response in
                guard response == .alertSecondButtonReturn else { return continuation.resume(returning: .declined) }
                let alwaysAllow = canAlwaysAllow && alert?.suppressionButton?.state == .on
                continuation.resume(returning: alwaysAllow ? .always : .once)
            }
        }
    }

    private static func shown(_ name: String) -> String {
        printable(name).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(64).description
    }

    private static func shown(address: String) -> String {
        let kept = printable(address)
        return kept.count > 200 ? "\(kept.prefix(120))…\(kept.suffix(79))" : kept
    }

    private static func printable(_ text: String) -> String {
        String(
            String.UnicodeScalarView(
                text.unicodeScalars.filter { scalar in
                    switch scalar.properties.generalCategory {
                    case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                        false
                    default: true
                    }
                }))
    }

    func approveQuitWithDownloads(count: Int, dismissal: BrowserPromptDismissal? = nil) async -> Bool {
        let alert = makeAlert(
            title: String(localized: "Quit and cancel \(count) downloads in progress?"),
            style: .warning,
            buttons: [String(localized: "Keep Browsing"), String(localized: "Quit")])
        alert.buttons.first?.keyEquivalent = "\u{1b}"
        return await run(alert, comesForward: true, dismissal: dismissal) == .alertSecondButtonReturn
    }

    // MARK: - Actions - Presentation

    private func run(
        _ alert: NSAlert, on preferred: NSWindow? = nil, comesForward: Bool = false,
        dismissal: BrowserPromptDismissal? = nil
    ) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            present(alert, on: preferred, comesForward: comesForward, dismissal: dismissal) {
                continuation.resume(returning: $0)
            }
        }
    }

    private func present(
        _ alert: NSAlert, on preferred: NSWindow? = nil, comesForward: Bool = false,
        dismissal: BrowserPromptDismissal? = nil,
        completion: @escaping @MainActor @Sendable (NSApplication.ModalResponse) -> Void
    ) {
        guard dismissal?.isDismissed != true else { return completion(.cancel) }
        if comesForward, !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let host = preferred ?? hostWindow
        Self.adapt(alert, to: host)
        guard let window = host else {
            dismissal?.attach { [weak alert] in
                guard let alert, alert.window.isVisible else { return }
                NSApp.stopModal(withCode: .cancel)
            }
            completion(alert.runModal())
            return
        }
        guard window.isVisible else { return completion(.cancel) }
        dismissal?.attach { [weak window, weak alert] in
            guard let window, let alert, alert.window.sheetParent === window else { return }
            window.endSheet(alert.window, returnCode: .cancel)
        }
        alert.beginSheetModal(for: window, completionHandler: completion)
    }

    /// Matches alert text contrast to the glass background behind it.
    private static func adapt(_ alert: NSAlert, to window: NSWindow?) {
        guard let window, let behind = colorBehind(window)?.usingColorSpace(.sRGB) else { return }
        let light = 0.2126 * behind.redComponent + 0.7152 * behind.greenComponent + 0.0722 * behind.blueComponent
        alert.window.appearance = NSAppearance(named: light < 0.4 ? .darkAqua : .aqua)
    }

    private func present(
        _ panel: NSOpenPanel, completion: @escaping @MainActor @Sendable (NSApplication.ModalResponse) -> Void
    ) {
        guard let window = hostWindow else { return completion(panel.runModal()) }
        guard window.isVisible else { return completion(.cancel) }
        panel.beginSheetModal(for: window, completionHandler: completion)
    }
}

/// A table that takes Return as its question's default button would, which a focused table keeps to itself.
private final class ReturnTakingTable: NSTableView {
    var confirm: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        guard ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers) else { return super.keyDown(with: event) }
        if !event.isARepeat { confirm() }
    }
}

/// The accounts of a passkey question, one of which is always selected. A double-click takes one at once.
private final class PasskeyAccountList: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    // MARK: - Static Variables

    private static let rowHeight: CGFloat = 40
    /// The rows that show before the list scrolls, with half of the next one to say so.
    private static let shownRows: CGFloat = 5.5

    // MARK: - Variables

    let table = ReturnTakingTable()
    private let accounts: [PasskeyAccount]
    private let confirm: () -> Void

    var selectedID: UUID? { accounts.indices.contains(table.selectedRow) ? accounts[table.selectedRow].id : nil }

    // MARK: - Initializers

    init(_ accounts: [PasskeyAccount], confirm: @escaping () -> Void) {
        self.accounts = accounts
        self.confirm = confirm
        let height = Self.rowHeight * min(CGFloat(accounts.count), Self.shownRows)
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: height + 2))
        let column = NSTableColumn()
        column.width = 260
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.style = .plain
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(confirmRow)
        table.confirm = confirm
        table.setAccessibilityLabel(String(localized: "Passkeys"))
        documentView = table
        hasVerticalScroller = CGFloat(accounts.count) > Self.shownRows
        borderType = .lineBorder
        table.reloadData()
        table.selectRowIndexes([0], byExtendingSelection: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    // MARK: - Actions - Rows

    @objc private func confirmRow() { if table.clickedRow >= 0 { confirm() } }

    func numberOfRows(in tableView: NSTableView) -> Int { accounts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let account = accounts[row]
        let title = NSTextField(labelWithString: account.title)
        title.font = .systemFont(ofSize: 13)
        let detail = NSTextField(labelWithString: account.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for label in [title, detail] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0
        labels.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.textField = title
        cell.addSubview(labels)
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            labels.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
