import SwiftUI

/// What to do about a page in another language now: translate it to one of the
/// languages the person reads, stop, or bring its original back. Nothing for a
/// page in a language the person reads.
struct BrowserTranslationMenuItem: View {
    let translation: BrowserPageTranslation

    var body: some View {
        if let reason = translation.unavailableReason {
            Button(reason, systemImage: "translate") {}.disabled(true)
        }
        if translation.isWorking || translation.phase == .translated {
            Button {
                translation.act()
            } label: {
                Label {
                    Text(translation.actionTitle)
                } icon: {
                    Image(systemName: translation.isWorking ? "stop.circle" : "arrow.uturn.backward")
                }
            }
        }
        ForEach(translation.choices, id: \.self) { language in
            Button("Translate to \(BrowserPageTranslation.name(of: language))", systemImage: "translate") {
                translation.translate(to: language)
            }
        }
    }
}
