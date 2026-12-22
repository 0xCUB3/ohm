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
/// The native title bar shows the page title and origin/private badge; the web
/// view fills the entire content area.
struct BrowserQuickWindowView: View {
    let page: BrowserPage
    let fallbackURL: URL
    weak var window: NSWindow?

    var body: some View {
        let title = BrowserMacWindows.quickWindowTitle(for: page, fallbackURL: fallbackURL)
        let subtitle = BrowserMacWindows.quickWindowSubtitle(for: page, fallbackURL: fallbackURL)
        BrowserPlatformWebView(
            page: page,
            isPageActive: true,
            focusRestorationGate: BrowserWebFocusRestorationGate(
                browserChromeOwnsFocus: false,
                pageChromeOwnsFocus: page.isFindPresented || page.showsFailure
            )
        )
        .modifier(BrowserPagePermissionPrompts(page: page))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if page.live.isLoading, page.estimatedProgress > 0, page.estimatedProgress < 1 {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: proxy.size.width * page.estimatedProgress, height: 2)
                }
                .frame(height: 2)
                .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(
            page.isPrivateBrowsing ? .dark : BrowserDeviceAppearanceStore.shared.colorScheme
        )
        .onAppear {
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
