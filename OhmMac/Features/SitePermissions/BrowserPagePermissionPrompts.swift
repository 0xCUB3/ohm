import AppKit
import SwiftUI

/// Asks what the page on screen asks, on its own window: whether the site may
/// use a camera, a location or anything else it needs an answer for, whichever
/// engine shows it, and whether a site whose pop-up was held back may open
/// them.
struct BrowserPagePermissionPrompts: ViewModifier {
    // MARK: - Variables

    let page: BrowserPage
    var report: (BrowserNotice) -> Void = { BrowserNoticeCenter.shared.post($0) }

    func body(content: Content) -> some View {
        content
            .modifier(BrowserSitePermissionHost(page: page))
            .onChange(of: page.blockedPopupNotice, initial: true) { _, notice in offerPopups(notice) }
    }

    // MARK: - Actions - Asking

    private func offerPopups(_ notice: BrowserBlockedPopupNotice?) {
        guard let notice, notice.status.offersAllow else { return }
        let document = page.blockedPopupState.documentIdentifier
        report(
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

    /// The view that shows the page went, or the request did. The person
    /// answered nothing, so a request that still waits goes on waiting.
    func close() {
        guard answer != nil else { return }
        answer = nil
        sheet.sheetParent?.endSheet(sheet)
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
                    let event = NSApp.currentEvent
                    let escape = event?.type == .keyDown && event?.keyCode == 53
                    answer(savesDenial(remembers: remembers, escape: escape) ? .denyPersistently : .denyOnce)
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

    // MARK: - Actions - Answering

    // gdp: law Escape never saves a denial: escape implies !result
    // gdp: law Saving requires consent: result implies remembers
    // gdp: law Explicit denial is remembered: (remembers && !escape) implies result
    private func savesDenial(remembers: Bool, escape: Bool) -> Bool {
        return remembers && !escape
    }
}
