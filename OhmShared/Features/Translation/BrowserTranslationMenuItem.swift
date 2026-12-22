import SwiftUI

/// The one thing to do about a page in another language now: translate it,
/// stop, or bring its original back. Nothing for a page in a language the
/// person reads.
struct BrowserTranslationMenuItem: View {
    let translation: BrowserPageTranslation

    var body: some View {
        if translation.isOffered {
            Button {
                translation.act()
            } label: {
                Label {
                    Text(translation.actionTitle)
                } icon: {
                    Image(systemName: translation.isWorking ? "stop.circle" : "translate")
                }
            }
        }
    }
}
