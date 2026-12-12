import SwiftUI

struct BrowserPopupWindowPresentation: ViewModifier {
    let pages: BrowserPagePool

    @Environment(\.browserMacWindows) private var windows

    func body(content: Content) -> some View {
        content.onAppear {
            pages.popupWindowPresenter = { [windows] request in
                let windowRequest = BrowserMacWindowRequest.temporary(
                    sourceWindowID: request.targetWindowID,
                    assignment: request.assignment
                )
                windows?.open(windowRequest, activation: .key)
            }
        }
    }
}
