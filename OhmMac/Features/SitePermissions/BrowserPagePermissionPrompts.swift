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

/// One site's request, as a sheet on the window that shows its page.
@MainActor
final class BrowserSitePermissionAlert {
    // MARK: - Variables

    private let alert = NSAlert()

    // MARK: - Initializers

    init(_ request: BrowserPagePermissionController.Request) {
        alert.messageText = String(localized: request.permission.question)
        alert.informativeText =
            request.origin == request.topLevelOrigin
            ? request.origin.host
            : String(localized: "\(request.origin.host), in a page from \(request.topLevelOrigin.host)")
        alert.icon = NSImage(systemSymbolName: request.permission.symbol, accessibilityDescription: nil)
        // A page can ask while the person types, so Return grants nothing.
        alert.addButton(withTitle: String(localized: "Allow")).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Don’t Allow")).keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Remember for this website")
        alert.suppressionButton?.state = .on
    }

    // MARK: - Actions - Showing

    func show(on window: NSWindow, answer: @escaping @MainActor (BrowserSitePermissionPromptResponse) -> Void) {
        alert.beginSheetModal(for: window) { [alert] response in
            MainActor.assumeIsolated {
                // Escape puts this one request away, and never saves a block.
                let remembers = alert.suppressionButton?.state == .on && NSApp.currentEvent?.type != .keyDown
                switch response {
                case .alertFirstButtonReturn: answer(remembers ? .grantPersistently : .allowOnce)
                case .alertSecondButtonReturn: answer(remembers ? .denyPersistently : .denyOnce)
                // The page went, so nobody waits on an answer.
                default: answer(.denyOnce)
                }
            }
        }
    }

    func close() {
        guard let parent = alert.window.sheetParent else { return }
        parent.endSheet(alert.window, returnCode: .cancel)
    }
}
