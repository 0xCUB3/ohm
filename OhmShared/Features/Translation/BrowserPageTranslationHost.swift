import SwiftUI
import Translation

/// Runs a page's translation in the view that shows the page, which is where
/// Apple's sessions live and where the system asks before it downloads a
/// language.
struct BrowserPageTranslationHost: ViewModifier {
    // MARK: - Types

    /// The page this view shows, and whether it waits to be translated.
    private struct Waiting: Equatable {
        let page: ObjectIdentifier
        let isOffered: Bool
    }

    private struct NoticeScope: Hashable {
        let windowID: UUID
        let spaceID: UUID
    }

    // MARK: - Static Variables

    /// How long a page stays on screen before it is taken as the one the
    /// person came to, rather than one they swipe past.
    private static let settling = Duration.milliseconds(300)
    @MainActor private static var noticedSites: [NoticeScope: Set<String>] = [:]

    // MARK: - Variables

    let translation: BrowserPageTranslation
    /// Tells the person why a page they wanted translated wasn't, and on
    /// iPhone and iPad, where no button shows it, how a translation goes.
    let report: (BrowserNotice) -> Void

    #if os(iOS)
        @Environment(\.liveSessionWindowID) private var windowID
        @State private var privateNoticedSites: Set<String> = []
    #endif

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .translationTask(translation.configuration) { @MainActor session in
                await translation.run(using: BrowserSystemTranslator(session: session))
            }
            .task(id: Waiting(page: ObjectIdentifier(translation), isOffered: translation.phase == .offered)) {
                guard translation.phase == .offered, (try? await Task.sleep(for: Self.settling)) != nil,
                    translation.phase == .offered
                else { return }
                if translation.isInterrupted { return translation.resume() }
                #if os(iOS)
                    offerOnce()
                #endif
            }
            .onChange(of: translation.problem) { _, problem in
                if let problem { report(BrowserNotice(message: problem.message, systemImage: "translate")) }
            }
            #if os(iOS)
                .onChange(of: translation.phase) { previous, phase in tell(of: phase, after: previous) }
            #endif
    }

    // MARK: - Actions - Notices

    #if os(iOS)
        private func offerOnce() {
            guard notesSite() else { return }
            report(
                BrowserNotice(
                    message: String(localized: "Page in \(translation.sourceName)"), systemImage: "translate",
                    action: BrowserNoticeAction(title: String(localized: "Translate")) { [translation] in
                        translation.translate(to: translation.targetID)
                    }))
        }

        private func tell(of phase: BrowserPageTranslation.Phase, after previous: BrowserPageTranslation.Phase) {
            switch (previous, phase) {
            case (.translating, .translating): break
            case (_, .translating):
                // Someone who translates the site knows it can be.
                _ = notesSite()
                report(BrowserNotice(message: String(localized: "Translating…"), systemImage: "translate"))
            case (.translating, .translated):
                report(
                    BrowserNotice(
                        message: String(localized: "Translated to \(translation.targetName)"),
                        systemImage: "translate",
                        action: BrowserNoticeAction(title: String(localized: "View Original")) { [translation] in
                            translation.showOriginal()
                        }))
            default: break
            }
        }

        /// Notes the page's site for this window, and answers whether it is
        /// the first time.
        private func notesSite() -> Bool {
            Self.notesSite(translation, in: windowID, privateSites: &privateNoticedSites)
        }
    #endif

    static func notesSite(
        _ translation: BrowserPageTranslation, in windowID: UUID?, privateSites: inout Set<String>
    ) -> Bool {
        guard let site = translation.site else { return false }
        guard !translation.isPrivateBrowsing, let windowID, let spaceID = translation.noticeSpaceID else {
            return privateSites.insert(site).inserted
        }
        let scope = NoticeScope(windowID: windowID, spaceID: spaceID)
        return noticedSites[scope, default: []].insert(site).inserted
    }
}
