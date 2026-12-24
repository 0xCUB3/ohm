import SwiftUI
import Translation

/// Runs a page's translation in the view that shows the page, which is where
/// Apple's sessions live and where the system asks before it downloads a
/// language.
struct BrowserPageTranslationHost: ViewModifier {
    // MARK: - Variables

    let translation: BrowserPageTranslation
    /// Tells the person why a page they wanted translated wasn't.
    let report: (BrowserNotice) -> Void

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .translationTask(translation.configuration) { @MainActor session in
                await translation.run(using: BrowserSystemTranslator(session: session))
            }
            .onChange(of: translation.problem) { _, problem in
                if let problem { report(BrowserNotice(message: problem.message, systemImage: "translate")) }
            }
    }
}
