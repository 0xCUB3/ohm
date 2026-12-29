import Foundation
import Observation

// MARK: - Types

/// Login chosen on a username-only step, reused by the following password step.
struct BrowserCredentialChosenAccount: Equatable, Sendable {
    static let lifetime: TimeInterval = 5 * 60
    let credentialID: UUID
    let origin: CredentialOrigin
    let chosenAt: Date
}

struct BrowserCredentialUsernameHint: Equatable, Sendable {
    let origin: CredentialOrigin
    let topLevelOrigin: CredentialOrigin
    let username: String
    let capturedAt: Date

    /// Whether `other` shares the same host or parent domain as this hint's frame or page.
    /// Used only as a save-candidate username fallback; autofill still requires exact origins.
    func matchesSite(of other: CredentialOrigin) -> Bool {
        let a = origin.host.lowercased()
        let b = topLevelOrigin.host.lowercased()
        let c = other.host.lowercased()
        guard c == a || c == b else {
            return Self.shareParent(a, c) || Self.shareParent(b, c)
        }
        return true
    }

    private static func shareParent(_ first: String, _ second: String) -> Bool {
        let left = first.split(separator: ".")
        let right = second.split(separator: ".")
        return left.count >= 2 && right.count >= 2
            && left.suffix(2) == right.suffix(2)
            && !["co", "com", "org", "net", "gov", "ac", "edu"].contains(String(left[left.count - 2]))
    }
}

/// Core-decided form message with its origin, fill target, and timestamp.
struct BrowserCredentialObservation<FillTarget> {
    let message: BrowserCredentialFormMessage
    let frameOrigin: CredentialOrigin
    let topLevelOrigin: CredentialOrigin
    let fillTarget: FillTarget?
    let decision: CredentialCaptureDecision
    let now: Date
    var fallbackUsername: String? = nil
}

/// Short-lived credential state for one retained browser page, pinned to its immutable Space ID.
/// `FillTarget` is opaque (`WKFrameInfo` on WebKit, a test value elsewhere).
@Observable
@MainActor
final class BrowserCredentialPageState<FillTarget> {
    private struct Prompt {
        var request: BrowserCredentialFillRequest
        let formID: String
        let target: FillTarget
    }

    private enum Submission {
        case held(BrowserCredentialSaveCandidate)
        case offered(BrowserCredentialSaveCandidate)
    }

    let spaceID: UUID
    @ObservationIgnored private let core: OhmKernel
    private var prompt: Prompt?
    private var submission: Submission?
    @ObservationIgnored private var chosenAccount: BrowserCredentialChosenAccount?
    private(set) var keyPress: BrowserCredentialKeyPress?
    @ObservationIgnored private var pendingUsernameHint: BrowserCredentialUsernameHint?
    @ObservationIgnored private var usernameExpirationTask: Task<Void, Never>?
    @ObservationIgnored private var candidateExpirationTask: Task<Void, Never>?

    var fillRequest: BrowserCredentialFillRequest? { prompt?.request }
    var saveCandidate: BrowserCredentialSaveCandidate? {
        if case .offered(let candidate) = submission { candidate } else { nil }
    }
    private var heldCandidate: BrowserCredentialSaveCandidate? {
        if case .held(let candidate) = submission { candidate } else { nil }
    }

    /// True when an extension handles passwords for the page's profile.
    @ObservationIgnored var passwordsHandledElsewhere = false {
        didSet {
            guard passwordsHandledElsewhere else { return }
            dismissFillRequest()
            dismissSaveCandidate()
        }
    }

    init(spaceID: UUID, core: OhmKernel) {
        self.spaceID = spaceID
        self.core = core
    }

    /// Applies one validated form message; credentials stay on this side of the core boundary.
    func receive(
        _ message: BrowserCredentialFormMessage, frameOrigin: CredentialOrigin, topLevelOrigin: CredentialOrigin,
        isMainFrame: Bool, fillTarget: FillTarget?
    ) {
        guard let event = message.event.captureEvent else {
            if let key = message.key {
                press(key, from: message, frameOrigin: frameOrigin)
            } else {
                followField(message, frameOrigin: frameOrigin, isMainFrame: isMainFrame)
            }
            return
        }
        let now = Date.now
        let facts = CredentialFormFacts(
            event: event, frameOrigin: frameOrigin, topLevelOrigin: topLevelOrigin, isMainFrame: isMainFrame,
            hasFormID: message.formID != nil, fields: message.fields, focusedField: message.focusedField,
            submission: message.submission, filledUsername: false,
            hasVisiblePasswordField: message.hasVisiblePasswordField, hasFillTarget: fillTarget != nil,
            fieldRectInTopViewport: message.fieldRectInTopViewport)
        let pending = message.event.weighsPendingCandidate ? heldCandidate : nil
        let hint = pendingUsernameHint
        let fallbackHint = message.event == .submit ? sameSiteUsername(for: frameOrigin, now: now) : nil
        guard let decision = captureDecision(facts, usernameHint: hint, pendingCandidate: pending, now: now) else {
            if message.event.closesFillWhenRefused { dismissFillRequest() }
            return
        }
        if decision.clearsUsernameHint { clearUsernameHint() }
        decision.action.take(
            BrowserCredentialObservation(
                message: message, frameOrigin: frameOrigin, topLevelOrigin: topLevelOrigin, fillTarget: fillTarget,
                decision: decision, now: now, fallbackUsername: fallbackHint),
            on: self)
    }

    private func press(
        _ key: BrowserCredentialPopupKey, from message: BrowserCredentialFormMessage, frameOrigin: CredentialOrigin
    ) {
        guard let prompt, prompt.request.origin == frameOrigin, message.formID == prompt.formID else { return }
        keyPress = BrowserCredentialKeyPress(id: UUID(), key: key)
    }

    func fillTarget(for requestID: UUID) -> FillTarget? { prompt?.request.id == requestID ? prompt?.target : nil }

    private func followField(_ message: BrowserCredentialFormMessage, frameOrigin: CredentialOrigin, isMainFrame: Bool)
    {
        guard isMainFrame || message.fieldRectInTopViewport,
            let prompt, prompt.request.fieldRect != nil, message.formID == prompt.formID,
            prompt.request.origin == frameOrigin, let rect = message.fieldRect, rect != prompt.request.fieldRect
        else { return }
        self.prompt?.request = prompt.request.following(rect)
    }

    func fillContext(
        for requestID: UUID, credential: BrowserCredential
    ) throws -> (request: BrowserCredentialFillRequest, target: FillTarget) {
        let descriptor = credential.descriptor
        return try validatedFillContext(for: requestID, source: .saved) {
            descriptor.scope == .webForm
                && (try? core.fills($0.origin, from: descriptor.origins))?.contains(true) == true
        }
    }

    func generatedPasswordFillContext(
        for requestID: UUID
    ) throws -> (request: BrowserCredentialFillRequest, target: FillTarget) {
        try validatedFillContext(for: requestID, source: .generated)
    }
    private func validatedFillContext(
        for requestID: UUID, source: CredentialFillSource,
        allows: (BrowserCredentialFillRequest) -> Bool = { _ in true }
    ) throws -> (request: BrowserCredentialFillRequest, target: FillTarget) {
        guard let request = fillRequest, request.id == requestID,
            fillAllowed(from: source, into: request.passwordKind), allows(request),
            let target = fillTarget(for: requestID)
        else { throw BrowserCredentialFillError.staleOrMismatchedRequest }
        return (request, target)
    }

    func completeFill(username: String, requestID: UUID, credentialID: UUID? = nil) {
        guard let request = fillRequest, request.id == requestID else { return }
        chosenAccount = credentialID.flatMap { id in
            request.fields.password == nil && request.fields.username != nil
                ? BrowserCredentialChosenAccount(credentialID: id, origin: request.origin, chosenAt: .now) : nil
        }
        let facts = CredentialFormFacts(
            event: .filled, frameOrigin: request.origin, topLevelOrigin: request.topLevelOrigin,
            isMainFrame: request.fieldRect != nil, hasFormID: true, fields: [], focusedField: nil,
            submission: nil, filledUsername: true, hasVisiblePasswordField: nil, hasFillTarget: true,
            fieldRectInTopViewport: request.fieldRect != nil)
        if let d = captureDecision(facts, usernameHint: nil, pendingCandidate: nil, now: .now),
            d.action == .rememberUsername
        {
            rememberUsername(
                username, origin: request.origin, topLevelOrigin: request.topLevelOrigin,
                lifetime: d.usernameHintLifetime)
        }
        dismissFillRequest()
    }

    func completeGeneratedPasswordFill(requestID: UUID) { if fillRequest?.id == requestID { dismissFillRequest() } }
    func forgetChosenAccount() { chosenAccount = nil }
    func didStartNavigation() { dismissFillRequest() }
    func webContentProcessDidTerminate() { reset() }

    func awaitsPasswordStep(at origin: CredentialOrigin, now: Date) -> Bool {
        guard let chosenAccount, chosenAccount.origin == origin else { return false }
        return now.timeIntervalSince(chosenAccount.chosenAt) < BrowserCredentialChosenAccount.lifetime
    }
    func dismissFillRequest() {
        keyPress = nil
        prompt = nil
    }
    func dismissSaveCandidate() {
        candidateExpirationTask?.cancel()
        candidateExpirationTask = nil
        submission = nil
    }
    func didChangeTopLevelURL(to url: URL?) {
        guard let hint = pendingUsernameHint, let current = url.flatMap(CredentialOrigin.init(url:)),
            current != hint.topLevelOrigin
        else { return }
        if !hint.matchesSite(of: current) { clearUsernameHint() }
    }

    private func sameSiteUsername(for frameOrigin: CredentialOrigin, now: Date) -> String? {
        guard let hint = pendingUsernameHint,
            now.timeIntervalSince(hint.capturedAt) <= 5 * 60,
            hint.matchesSite(of: frameOrigin)
        else { return nil }
        return hint.username
    }
    func reset() {
        dismissFillRequest()
        dismissSaveCandidate()
        chosenAccount = nil
        clearUsernameHint()
    }

    private func rememberUsername(
        _ username: String, origin: CredentialOrigin, topLevelOrigin: CredentialOrigin, lifetime: TimeInterval
    ) {
        let hint = BrowserCredentialUsernameHint(
            origin: origin, topLevelOrigin: topLevelOrigin, username: username, capturedAt: .now)
        pendingUsernameHint = hint
        usernameExpirationTask?.cancel()
        usernameExpirationTask = expire(after: lifetime) { state in
            if state.pendingUsernameHint?.capturedAt == hint.capturedAt { state.clearUsernameHint() }
        }
    }

    private func expire(
        after lifetime: TimeInterval, _ action: @escaping @MainActor (BrowserCredentialPageState) -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            if !Task.isCancelled, let self { action(self) }
        }
    }

    private func captureDecision(
        _ facts: CredentialFormFacts, usernameHint: BrowserCredentialUsernameHint?,
        pendingCandidate: BrowserCredentialSaveCandidate?, now: Date
    ) -> CredentialCaptureDecision? {
        let capture = CredentialCapture(
            facts: facts,
            hint: usernameHint.map {
                .init(
                    origin: $0.origin, topLevelOrigin: $0.topLevelOrigin,
                    capturedAt: $0.capturedAt.timeIntervalSince1970)
            },
            pending: pendingCandidate.map {
                .init(origin: $0.origin, submittedAt: $0.submittedAt.timeIntervalSince1970)
            },
            now: now.timeIntervalSince1970)
        guard let d = try? core.query(capture), d.candidateLifetime > 0, d.usernameHintLifetime > 0 else { return nil }
        return d
    }

    private func fillAllowed(from source: CredentialFillSource, into passwordKind: CredentialPasswordKind) -> Bool {
        (try? core.query(CredentialFill(source: source, passwordKind: passwordKind)))?.isAllowed ?? false
    }

    private func username(for observation: BrowserCredentialObservation<FillTarget>) -> String? {
        switch observation.decision.usernameSource {
        case .explicit: observation.message.value(at: observation.decision.form.username)
        case .hint: pendingUsernameHint?.username
        case .currentPassword: ""
        case .none: nil
        }
    }

    private func clearUsernameHint() {
        usernameExpirationTask?.cancel()
        usernameExpirationTask = nil
        pendingUsernameHint = nil
    }
}

// MARK: - Actions - Capture

extension BrowserCredentialPageState: CredentialCapturePerformer {
    func ignore(_ observation: BrowserCredentialObservation<FillTarget>) {}
    func dismissFill(_ observation: BrowserCredentialObservation<FillTarget>) { dismissFillRequest() }
    func offerSave(_ observation: BrowserCredentialObservation<FillTarget>) {
        if let heldCandidate { submission = .offered(heldCandidate) }
    }
    func keepPending(_ observation: BrowserCredentialObservation<FillTarget>) {}
    func discardPending(_ observation: BrowserCredentialObservation<FillTarget>) { submission = nil }

    func rememberUsername(_ observation: BrowserCredentialObservation<FillTarget>) {
        guard let name = observation.message.value(at: observation.decision.form.username) else { return }
        rememberUsername(
            name, origin: observation.frameOrigin, topLevelOrigin: observation.topLevelOrigin,
            lifetime: observation.decision.usernameHintLifetime)
    }

    func offerFill(_ observation: BrowserCredentialObservation<FillTarget>) {
        let (msg, dec) = (observation.message, observation.decision)
        let form = dec.form
        guard dec.autofill == nil else { return dismissFillRequest() }
        guard dec.passwordKind != nil || dec.codeFields != nil, !passwordsHandledElsewhere,
            let formID = msg.formID, let target = observation.fillTarget
        else { return }
        let kind = dec.passwordKind ?? .current
        let takesPassword = dec.passwordKind == .current && dec.codeFields == nil && form.currentPassword != nil
        let waiting = takesPassword && awaitsPasswordStep(at: observation.frameOrigin, now: observation.now)
        let chosen =
            waiting
            ? chosenAccount?.credentialID
            : takesPassword && prompt?.formID == formID ? fillRequest?.chosenCredentialID : nil
        if waiting { chosenAccount = nil }
        // Leave hidden username fields untouched.
        let userField = msg.field(at: form.username)?.isVisible == true ? form.username : nil
        let ruleField = msg.field(at: kind == .new ? form.newPasswords.first : msg.focusedField)
        let reqs =
            ruleField.map {
                PasswordRequirements(minLength: $0.minLength, maxLength: $0.maxLength, rules: $0.passwordRules)
            } ?? .none
        let fields = BrowserCredentialFillFields(
            username: userField, password: form.currentPassword, newPasswords: form.newPasswords)
        let request = BrowserCredentialFillRequest(
            id: UUID(), origin: observation.frameOrigin, topLevelOrigin: observation.topLevelOrigin,
            usernameHint: username(for: observation), passwordKind: kind, isCrossOriginFrame: dec.isCrossOriginFrame,
            requestedAt: observation.now, fieldRect: dec.anchorsToField ? msg.fieldRect : nil,
            fields: fields, requirements: reqs, codeFields: dec.codeFields, chosenCredentialID: chosen)
        prompt = Prompt(request: request, formID: formID, target: target)
    }

    func captureCandidate(_ observation: BrowserCredentialObservation<FillTarget>) {
        guard !passwordsHandledElsewhere else { return }
        let (msg, dec) = (observation.message, observation.decision)
        let form = dec.form
        guard let password = msg.value(at: form.keptPassword), let kind = dec.passwordKind,
            form.newPasswords.allSatisfy({ msg.value(at: $0).map { $0 == password } ?? true })
        else { return }
        let name = username(for: observation)?.nilIfEmpty ?? observation.fallbackUsername ?? ""
        dismissSaveCandidate()
        let current = dec.usernameSource == .currentPassword ? msg.value(at: form.currentPassword) : nil
        let candidate = BrowserCredentialSaveCandidate(
            id: UUID(), origin: observation.frameOrigin, topLevelOrigin: observation.topLevelOrigin,
            username: name, password: password, passwordKind: kind, isCrossOriginFrame: dec.isCrossOriginFrame,
            submittedAt: observation.now, currentPassword: current)
        dismissFillRequest()
        clearUsernameHint()
        submission = .held(candidate)
        candidateExpirationTask = expire(after: dec.candidateLifetime) { $0.dismissSaveCandidate() }
    }
}

enum BrowserCredentialFillError: Error, Equatable {
    case staleOrMismatchedRequest
    case formChanged
}
