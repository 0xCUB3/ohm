import AppKit
import SwiftUI

/// Asks what the page on screen asks, on its own window: whether the site may
/// use a camera, a location or anything else it needs an answer for, whichever
/// engine shows it, and whether a site whose pop-up was held back may open
/// them. A page no window shows waits, and its request ends unanswered.
struct BrowserPagePermissionPrompts: ViewModifier {
    // MARK: - Variables

    let page: BrowserPage
    @State private var host = UUID()
    @State private var attached: BrowserPagePermissionController?
    @State private var asking: BrowserSitePermissionAlert?

    func body(content: Content) -> some View {
        content
            .onChange(of: page.corePage.id, initial: true) {
                detach()
                attached = page.sitePermissionRequests
                attached?.attachHost(host)
            }
            .onDisappear(perform: detach)
            .onChange(of: page.sitePermissionRequests.current?.id, initial: true) { ask() }
            .onChange(of: page.blockedPopupNotice) { _, notice in offerPopups(notice) }
    }

    // MARK: - Actions - Asking

    private func detach() {
        attached?.detachHost(host)
        attached = nil
        asking?.close()
        asking = nil
    }

    private func ask() {
        asking?.close()
        asking = nil
        let requests = page.sitePermissionRequests
        guard let request = requests.current, let window = page.nativeView.window else { return }
        let alert = BrowserSitePermissionAlert(request)
        asking = alert
        alert.show(on: window) { requests.resolve(request.id, response: $0) }
    }

    private func offerPopups(_ notice: BrowserBlockedPopupNotice?) {
        guard let notice, notice.status.offersAllow else { return }
        let document = page.blockedPopupState.documentIdentifier
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "Pop-up blocked on \(notice.origin.host)"),
                systemImage: SitePermission.popups.symbol,
                action: BrowserNoticeAction(title: String(localized: "Allow")) { [weak page] in
                    page?.allowAutomaticPopupsForBlockedSite(shownFor: notice.origin, document: document)
                }))
    }
}

/// One site's request, as a sheet on the window that shows its page, laid out
/// as Safari's, which shows no icon.
@MainActor
final class BrowserSitePermissionAlert {
    // MARK: - Variables

    private let sheet: NSWindow
    private var answer: (@MainActor (BrowserSitePermissionPromptResponse) -> Void)?

    // MARK: - Initializers

    init(_ request: BrowserPagePermissionController.Request) {
        sheet = NSWindow(
            contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        let question = String(
            format: String(localized: request.permission.siteQuestion), request.origin.host)
        sheet.title = question
        let embeddedIn = request.origin == request.topLevelOrigin ? nil : request.topLevelOrigin.host
        sheet.contentViewController = NSHostingController(
            rootView: BrowserSitePermissionQuestion(question: question, embeddingHost: embeddedIn) {
                [weak self] in self?.close(answering: $0)
            })
    }

    // MARK: - Actions - Showing

    func show(on window: NSWindow, answer: @escaping @MainActor (BrowserSitePermissionPromptResponse) -> Void) {
        self.answer = answer
        window.beginSheet(sheet)
    }

    /// The page went, so nobody waits on an answer.
    func close() {
        close(answering: .denyOnce)
    }

    private func close(answering response: BrowserSitePermissionPromptResponse) {
        guard let answer else { return }
        self.answer = nil
        sheet.sheetParent?.endSheet(sheet)
        answer(response)
    }
}

private struct BrowserSitePermissionQuestion: View {
    // MARK: - Static Variables

    /// The width of Safari's.
    private static let width: CGFloat = 279

    // MARK: - Variables

    let question: String
    /// The site of the page the asking one is part of, when it is another.
    let embeddingHost: String?
    let answer: (BrowserSitePermissionPromptResponse) -> Void
    @State private var remembers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: question).bold()
                if let embeddingHost { Text("In a page from \(embeddingHost)").font(.system(size: 11)) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            Toggle("Remember my decision", isOn: $remembers)
                .toggleStyle(.checkbox)
                .padding(.horizontal, 6)
            // A page can ask while the person types, so Return grants nothing,
            // and Escape puts this one request away without saving a block.
            HStack(spacing: 8) {
                Button {
                    answer(remembers && NSApp.currentEvent?.type != .keyDown ? .denyPersistently : .denyOnce)
                } label: {
                    Text("Don’t Allow").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    answer(remembers ? .grantPersistently : .allowOnce)
                } label: {
                    Text("Allow").frame(maxWidth: .infinity)
                }
            }
            .controlSize(.large)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(width: Self.width)
    }
}
