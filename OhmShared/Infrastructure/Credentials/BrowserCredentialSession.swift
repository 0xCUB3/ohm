import Foundation
import Observation

/// A page's credential capture and fill, on either engine. Messages arrive
/// from the credential content bridge; fills are evaluated back into the
/// document that asked.
///
/// Only the person's own input opens Ohm's popup or answers it. While an
/// agent's input is on its way to the page, every document the bridge runs
/// in has heard of it first, so none offers a fill or passes a key to the
/// popup until the engine has delivered all of it.
@Observable
@MainActor
final class BrowserCredentialSession {
    // MARK: - Types

    /// Where a fill lands: the form, the page script's reading of its fields
    /// that the core chose them from, and the frame.
    typealias FillTarget = (formID: String, readingID: Int, frame: BrowserContentFrame)
    typealias Evaluate = @MainActor (String, [String: Any], BrowserContentFrame) async throws -> Any?
    /// Evaluates in the page's current main document, whichever one that is.
    typealias EvaluateInMainFrame = @MainActor (String, [String: Any]) async throws -> Any?

    // MARK: - Static Variables

    /// The most documents besides the main one that an agent's input is told
    /// to; the oldest named goes first.
    private static let maximumDocuments = 32
    /// How long an agent's input waits for the page's documents to hear of
    /// it before it goes ahead.
    private static let agentInputNoticeTimeout = Duration.seconds(1)

    // MARK: - Variables

    let state: BrowserCredentialPageState<FillTarget>
    private(set) var isEnabled: Bool
    /// Hears what the person pressed, and in which frame.
    @ObservationIgnored var pressed: ((BrowserCredentialFormMessage, BrowserContentFrame, CredentialOrigin) -> Void)?
    /// The latest frame of the page that is a provider's own, as Google's button is.
    @ObservationIgnored private(set) var providerFrame: BrowserContentFrame?
    @ObservationIgnored private let supportsAccess: Bool
    @ObservationIgnored private let httpAuthentication: BrowserHTTPAuthenticationSession
    /// The request whose popup holds its field's keys, where that field is,
    /// and its origin, kept until the popup gives them back: a closing
    /// popup's request has already lost its fill target.
    @ObservationIgnored private var heldKeys: (requestID: UUID, target: FillTarget, origin: CredentialOrigin)?
    /// The agents' inputs on their way to the page, by the name the page's
    /// documents were told each by, with the documents told besides the
    /// main one, which hear when it is through whatever they became since.
    @ObservationIgnored private var agentInputs: [UUID: [BrowserContentFrame]] = [:]
    /// Whether an agent's input is on its way to the page.
    var isAgentActing: Bool { !agentInputs.isEmpty }
    /// The documents the bridge reported from that the engine names, newest
    /// last, which hear of each agent's input.
    @ObservationIgnored private var documents: [BrowserContentFrame] = []
    /// What each notice of an agent's input still waits for: how many of the
    /// documents told have to answer, and the caller waiting on them.
    @ObservationIgnored private var noticeWaits: [UUID: (remaining: Int, waiter: CheckedContinuation<Void, Never>)] =
        [:]

    // MARK: - Initializers

    init(
        spaceID: UUID,
        core: OhmKernel,
        supportsAccess: Bool,
        isEnabled: Bool,
        httpAuthentication: BrowserHTTPAuthenticationSession
    ) {
        state = BrowserCredentialPageState(spaceID: spaceID, core: core)
        self.supportsAccess = supportsAccess
        self.isEnabled = supportsAccess && isEnabled
        self.httpAuthentication = httpAuthentication
    }

    // MARK: - Actions - Messages

    func receive(_ body: Any, from frame: BrowserContentFrame, topLevelURL: URL?, evaluate: Evaluate? = nil) {
        guard isEnabled,
            let message = BrowserCredentialFormMessage(body: body),
            let frameOrigin = CredentialOrigin(
                securityProtocol: frame.securityProtocol,
                host: frame.host,
                port: frame.port
            ),
            let topLevelURL,
            let topLevelOrigin = CredentialOrigin(url: topLevelURL)
        else { return }
        remember(frame)
        if !frame.isMainFrame, frameOrigin.host != topLevelOrigin.host,
            SignInProvider.all.contains(where: { $0.addresses.contains(frameOrigin.host) })
        {
            providerFrame = frame
        }
        if message.event == .press {
            pressed?(message, frame, frameOrigin)
            return
        }
        // What an agent's input set off is not the person's: it neither opens
        // the popup nor answers it.
        guard agentInputs.isEmpty || !message.event.drivesPopup else { return }
        // A frame the engine draws in its own view can't measure where it
        // sits in the page; the engine does, so its field can be pointed at.
        let placed = frame.viewportOffset.map { message.placed(atFrameOffset: $0) } ?? message

        state.receive(
            placed,
            frameOrigin: frameOrigin,
            topLevelOrigin: topLevelOrigin,
            isMainFrame: frame.isMainFrame,
            fillTarget: message.formID.flatMap { formID in message.readingID.map { (formID, $0, frame) } }
        )
        if message.key == .dismiss, state.keyPress?.key == .dismiss {
            if let requestID = state.fillRequest?.id, heldKeys?.requestID == requestID {
                heldKeys = nil
            }
            state.dismissFillRequest()
        }
        // A password step that a login chosen on the username step waits for
        // takes it as soon as it shows, even where the page focuses nothing.
        if message.event == .documentState, message.hasVisiblePasswordField == true, state.fillRequest == nil,
            agentInputs.isEmpty, state.awaitsPasswordStep(at: frameOrigin, now: .now), let evaluate
        {
            Task {
                _ = try? await evaluate(
                    "return globalThis.__ohmCredentialBridge?.offerPasswordStep() === true;", [:], frame)
            }
        }
    }

    // MARK: - Actions - Fills

    /// Fills a saved login into the fields the core chose: its username, and
    /// its password where the form asks for one, so a username step takes
    /// the username alone. `vaults` are the ones the page's Space shares.
    func fill(
        _ credential: BrowserCredential, for requestID: UUID, vaults: [UUID] = [], evaluate: Evaluate
    ) async throws {
        guard isEnabled else {
            throw BrowserCredentialFillError.staleOrMismatchedRequest
        }
        let context = try state.fillContext(for: requestID, credential: credential, vaults: vaults)
        let fields = context.request.fields
        let entries = [
            fields.username.map { ["index": $0, "value": credential.descriptor.username] as [String: Any] },
            fields.password.map { ["index": $0, "value": credential.password] as [String: Any] },
        ].compactMap { $0 }
        try await fill(
            entries, generated: false, into: context.target, expectedOrigin: context.request.origin, evaluate: evaluate)
        state.completeFill(
            username: credential.descriptor.username, requestID: requestID, credentialID: credential.descriptor.id)
    }

    func fillGeneratedPassword(_ password: String, for requestID: UUID, evaluate: Evaluate) async throws {
        guard isEnabled else {
            throw BrowserCredentialFillError.staleOrMismatchedRequest
        }
        let context = try state.generatedPasswordFillContext(for: requestID)
        let entries = context.request.fields.newPasswords.map { ["index": $0, "value": password] as [String: Any] }
        try await fill(
            entries, generated: true, into: context.target, expectedOrigin: context.request.origin, evaluate: evaluate)
        state.completeGeneratedPasswordFill(requestID: requestID)
    }

    /// Fills the pieces the core spread a one-time code into, each into the
    /// field it named.
    func fillCode(_ entries: [OneTimeCodeEntry], for requestID: UUID, evaluate: Evaluate) async throws {
        guard isEnabled, let request = state.fillRequest, request.id == requestID, request.codeFields != nil,
            let target = state.fillTarget(for: requestID)
        else {
            throw BrowserCredentialFillError.staleOrMismatchedRequest
        }
        try await fill(
            entries.map { ["index": $0.field, "value": $0.text] }, generated: false, into: target,
            expectedOrigin: request.origin, evaluate: evaluate)
        state.dismissFillRequest()
    }

    /// What the form's username field holds now, empty when the person
    /// cleared it, for a password Ohm makes before the form is sent; nil
    /// when the form has no username field or it can't be read.
    func currentUsername(for requestID: UUID, evaluate: Evaluate) async -> String? {
        guard isEnabled, let context = try? state.generatedPasswordFillContext(for: requestID),
            let index = context.request.fields.username
        else { return nil }
        return try? await evaluate(
            "return globalThis.__ohmCredentialBridge?.valueOf(formID, readingID, index, expectedOrigin) ?? null;",
            [
                "formID": context.target.formID,
                "readingID": context.target.readingID,
                "index": index,
                "expectedOrigin": context.request.origin.description,
            ],
            context.target.frame) as? String
    }

    // MARK: - Actions - Popup

    /// Sends the request's field's arrow, Return and Escape keys to Ohm's
    /// popup while it is on show, or gives them back to the page. The keys go
    /// back to the field they were taken from, and only for the request that
    /// took them, so a stale release can't free a later popup's keys. No
    /// popup takes them while an agent's input is on its way.
    func holdKeys(_ hold: Bool, for requestID: UUID, evaluate: Evaluate) async {
        let target: FillTarget
        let origin: CredentialOrigin
        if hold {
            guard isEnabled,
                agentInputs.isEmpty,
                let request = state.fillRequest,
                request.id == requestID,
                let current = state.fillTarget(for: requestID)
            else { return }
            target = current
            origin = request.origin
            heldKeys = (requestID, current, origin)
        } else {
            guard let held = heldKeys, held.requestID == requestID else { return }
            target = held.target
            origin = held.origin
            heldKeys = nil
        }
        _ = try? await evaluate(
            "return globalThis.__ohmCredentialBridge?.holdKeys(formID, hold, false, expectedOrigin) === true;",
            ["formID": target.formID, "hold": hold, "expectedOrigin": origin.description], target.frame)
    }

    // MARK: - Actions - Agents

    /// Tells the page's documents that an agent's input is on its way, and
    /// answers the name it goes by once they heard, or had their time to.
    /// The popup on show closes and gives its keys back, and the login chosen
    /// on a username step is let go. Until `endAgentInput` with that name, no
    /// field offers a fill and no key answers the popup.
    func beginAgentInput(evaluate: Evaluate?, inMainFrame: EvaluateInMainFrame?) async -> UUID {
        let name = UUID()
        let told = evaluate == nil ? [] : documents
        agentInputs[name] = told
        state.dismissFillRequest()
        state.forgetChosenAccount()
        await tell(name, delivering: true, to: told, evaluate: evaluate, inMainFrame: inMainFrame)
        return name
    }

    /// Tells the page's documents that the agent's input `name` is through,
    /// once the engine delivered it.
    func endAgentInput(_ name: UUID, evaluate: Evaluate?, inMainFrame: EvaluateInMainFrame?) async {
        let told = agentInputs[name] ?? []
        let since = documents.filter { document in !told.contains { $0.document == document.document } }
        await tell(
            name, delivering: false, to: evaluate == nil ? [] : told + since, evaluate: evaluate,
            inMainFrame: inMainFrame)
        agentInputs[name] = nil
    }

    // MARK: - Mutators

    func setEnabled(_ isEnabled: Bool) {
        let resolvedValue = supportsAccess && isEnabled
        guard self.isEnabled != resolvedValue else { return }
        self.isEnabled = resolvedValue
        httpAuthentication.setCredentialStorageEnabled(resolvedValue)
        if !resolvedValue {
            state.reset()
        }
    }

    private func fill(
        _ entries: [[String: Any]],
        generated: Bool,
        into target: FillTarget,
        expectedOrigin: CredentialOrigin,
        evaluate: Evaluate
    ) async throws {
        guard !entries.isEmpty else { throw BrowserCredentialFillError.formChanged }
        let result = try await evaluate(
            "return globalThis.__ohmCredentialBridge?.fill(formID, readingID, entries, generated, expectedOrigin) === true;",
            [
                "formID": target.formID,
                "readingID": target.readingID,
                "entries": entries,
                "generated": generated,
                "expectedOrigin": expectedOrigin.description,
            ],
            target.frame
        )
        guard result as? Bool == true else {
            throw BrowserCredentialFillError.formChanged
        }
    }

    /// Keeps `frame`'s document, when the engine names it, for the notices
    /// of an agent's input.
    private func remember(_ frame: BrowserContentFrame) {
        guard let document = frame.document else { return }
        documents.removeAll { $0.document == document }
        documents.append(frame)
        if documents.count > Self.maximumDocuments { documents.removeFirst() }
    }

    /// Tells the page's main document and `told`, all at once, that agent's
    /// input `name` is on its way or through, and returns once each answered
    /// or `agentInputNoticeTimeout` passed. A document that answers it is
    /// gone is forgotten.
    private func tell(
        _ name: UUID, delivering: Bool, to told: [BrowserContentFrame], evaluate: Evaluate?,
        inMainFrame: EvaluateInMainFrame?
    ) async {
        let body = "return globalThis.__ohmCredentialBridge?.agentInput(name, delivering) === true;"
        let arguments: [String: Any] = ["name": name.uuidString, "delivering": delivering]
        let count = told.count + (inMainFrame == nil ? 0 : 1)
        guard count > 0 else { return }
        let noticeID = UUID()
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            noticeWaits[noticeID] = (count, waiter)
            if let inMainFrame {
                Task { @MainActor in
                    _ = try? await inMainFrame(body, arguments)
                    self.answer(noticeID)
                }
            }
            if let evaluate {
                for frame in told {
                    Task { @MainActor in
                        let heard = (try? await evaluate(body, arguments, frame)) as? Bool == true
                        if !heard { self.documents.removeAll { $0.document == frame.document } }
                        self.answer(noticeID)
                    }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: Self.agentInputNoticeTimeout)
                self.answer(noticeID, all: true)
            }
        }
    }

    /// One document told of an agent's input answered, or `all` ran out of
    /// time; the caller goes on once none is left to wait for.
    private func answer(_ noticeID: UUID, all: Bool = false) {
        guard var wait = noticeWaits[noticeID] else { return }
        wait.remaining -= 1
        guard all || wait.remaining == 0 else {
            noticeWaits[noticeID] = wait
            return
        }
        noticeWaits[noticeID] = nil
        wait.waiter.resume()
    }
}
