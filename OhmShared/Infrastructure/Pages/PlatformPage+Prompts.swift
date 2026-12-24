import Foundation

/// Shared authentication and permission prompt handling for both macOS and
/// iOS/iPadOS pages. Each platform supplies only its native HTTP auth sheet or
/// alert presenter (`presentHTTPAuthenticationPrompt(_:dismissal:)`).
extension BrowserPlatformPage {
    // MARK: - Actions - Prompts

    func ask(_ asked: AuthenticationAsked, dismissal: BrowserPromptDismissal) {
        let corePage = corePage
        let promptID = asked.promptID
        guard let challenge = BrowserAuthenticationChallenge(asked.question) else {
            corePage.answer(AnswerAuthentication(promptID: promptID, credential: nil))
            return
        }
        let session = httpAuthenticationSession
        Task { @MainActor [weak self] in
            let decision = await session.response(to: challenge) { prompt in
                await self?.presentHTTPAuthenticationPrompt(prompt, dismissal: dismissal)
            }
            corePage.answer(AnswerAuthentication(promptID: promptID, credential: decision.credential))
        }
    }

    func ask(_ asked: PermissionAsked, dismissal: BrowserPromptDismissal) {
        let question = asked.question
        let corePage = corePage
        let promptID = asked.promptID
        let requests = sitePermissionRequests
        let spaceName = spaceName
        Task { @MainActor [weak self] in
            let response = await requests.response(
                to: question.permission, origin: question.origin, topLevelOrigin: question.topLevelOrigin,
                spaceName: spaceName, promptID: promptID, dismissal: dismissal)
            guard !dismissal.isDismissed else { return }
            // A request nobody answered leaves the site free to ask again. So
            // does an Allow the system then refuses, which saves nothing, so
            // the site cannot gain the capability silently once it allows it.
            let isRefused =
                if let response, response.grants {
                    await self?.systemConsent.consents(to: question.permission) != true
                } else { false }
            guard !dismissal.isDismissed else { return }
            guard let response, !isRefused else {
                corePage.answer(LeavePermission(promptID: promptID))
                return
            }
            corePage.answer(
                AnswerPermission(promptID: promptID, grants: response.grants, remembers: response.savedDecision != nil))
        }
    }
}
