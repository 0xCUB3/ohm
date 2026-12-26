import AppKit
import SwiftUI

struct BrowserPopupWindowPresentation: ViewModifier {
    let pages: BrowserPagePool

    @Environment(\.browserMacWindows) private var windows

    func body(content: Content) -> some View {
        content.onAppear {
            pages.popupWindowPresenter = { [windows, weak pages] request in
                guard let pages else { return }
                windows?.openQuickWindow(request, from: pages)
            }
        }
    }
}

/// Content view for a compact popup Quick Window hosting one `BrowserPage`.
struct BrowserQuickWindowView: View {
    let page: BrowserPage
    let fallbackURL: URL
    weak var window: NSWindow?
    let notices: BrowserNotices
    let keep: () -> Void

    var body: some View {
        let title = BrowserMacWindows.quickWindowTitle(for: page, fallbackURL: fallbackURL)
        let subtitle = BrowserMacWindows.quickWindowSubtitle(for: page, fallbackURL: fallbackURL)
        VStack(spacing: 0) {
            Button("Keep as Tab", systemImage: "rectangle.stack.badge.plus", action: keep)
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(6)
            OrbitLiveWebPane(
                page: page,
                isPageActive: true,
                focusRestorationGate: BrowserWebFocusRestorationGate(
                    browserChromeOwnsFocus: false,
                    pageChromeOwnsFocus: page.isFindPresented || page.showsFailure
                ), report: notices.show
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            BrowserLoadingBar(page: page).frame(height: 2)
            if let notice = notices.shown {
                OrbitNoticeToastView(notice: notice) { notices.dismiss(notice) }
                    .allowsHitTesting(notice.action != nil)
                    .padding(.top, page.isFindPresented ? 84 : 38)
            }
        }
        .preferredColorScheme(
            page.isPrivateBrowsing ? .dark : BrowserDeviceAppearanceStore.shared.colorScheme
        )
        .onAppear {
            BrowserNoticeCenter.shared.register(notices) { [weak window] in window?.isKeyWindow == true }
            window?.title = title
            window?.subtitle = subtitle
        }
        .onChange(of: title) { _, next in
            window?.title = next
        }
        .onChange(of: subtitle) { _, next in
            window?.subtitle = next
        }
    }
}
