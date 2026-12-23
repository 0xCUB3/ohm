import Foundation

/// What a form message from Ohm's content script reports. Each event says
/// what shape its message must have, and what it is to the core's capture
/// rules.
struct BrowserCredentialFormEvent: Hashable, Sendable, Decodable {
    // MARK: - Static Variables

    /// A form without a password field was sent: a step that may name the account.
    static let username = BrowserCredentialFormEvent(
        name: "username", captureEvent: .username, accepts: sent)

    /// A field the person focused. It never carries a password.
    static let focus = BrowserCredentialFormEvent(
        name: "focus", captureEvent: .focus, closesFillWhenRefused: true, drivesPopup: true,
        accepts: { message in
            guard message.formID != nil, message.readingID != nil, message.isTrustedUserEvent,
                let fields = message.fields, let focused = message.focusedField,
                fields.contains(where: { $0.index == focused }),
                !message.containsSubmission, !message.hasInvalidValues
            else { return false }
            return message.values == nil || (message.valuesBelongToFields && !message.carriesPassword)
        })

    /// A form with a password field was sent.
    static let submit = BrowserCredentialFormEvent(
        name: "submit", captureEvent: .submit, accepts: sent)

    static let documentState = BrowserCredentialFormEvent(
        name: "documentState", captureEvent: .documentState, weighsPendingCandidate: true,
        accepts: { message in
            message.hasVisiblePasswordField != nil
                && !message.containsFields
                && !message.containsValues
                && !message.containsSubmission
                && !message.containsFocusedField
                && !message.containsKey
        })

    /// The focused field moved under the prompt already on show — the page
    /// scrolled, the window resized, or the reader changed the page's zoom.
    /// It carries geometry and nothing else, so it can never open a prompt,
    /// only move one.
    static let fieldGeometry = BrowserCredentialFormEvent(
        name: "fieldGeometry", captureEvent: nil,
        accepts: { message in
            // Geometry and nothing else. A trusted gesture is not asked for —
            // a scroll is not one — and no field or value is accepted, so the
            // event cannot be a way in for anything but a rect.
            message.formID != nil
                && message.fieldRect != nil
                && !message.containsFields
                && !message.containsValues
                && !message.containsSubmission
        })

    /// A key the page held back while Ohm's popup was open for the form. It
    /// carries the key and nothing else, so it can only move or answer the
    /// popup already on show.
    static let key = BrowserCredentialFormEvent(
        name: "key", captureEvent: nil, drivesPopup: true,
        accepts: { message in
            message.formID != nil
                && message.isTrustedUserEvent
                && message.key != nil
                && !message.containsFields
                && !message.containsValues
                && !message.containsSubmission
        })

    /// Something the person pressed, with what the page showed about being
    /// signed in. It may set out to sign them in with an account they have
    /// elsewhere.
    static let press = BrowserCredentialFormEvent(
        name: "press", captureEvent: nil,
        accepts: { message in
            message.isTrustedUserEvent
                && message.signIn != nil
                && !message.containsFields
                && !message.containsValues
                && !message.containsSubmission
        })

    /// A sent form: trusted, with its fields, how it was sent, and the values
    /// that belong to its fields.
    private static let sent: @Sendable (BrowserCredentialFormFields) -> Bool = { message in
        message.formID != nil
            && message.isTrustedUserEvent
            && message.fields != nil
            && message.submission != nil
            && !message.containsFocusedField
            && message.valuesBelongToFields
            && message.values?.isEmpty == false
    }

    static let all: [BrowserCredentialFormEvent] = [
        username, focus, submit, documentState, fieldGeometry, key, press,
    ]

    // MARK: - Variables

    /// The content script's name for the event.
    let name: String

    /// What the event is to the core's capture rules, or nil for an event
    /// that only moves the prompt already on show.
    let captureEvent: CredentialCaptureEvent?

    /// Whether the page closes the fill prompt it shows when the core refuses
    /// the event: a refused focus must not leave a prompt for another field.
    let closesFillWhenRefused: Bool

    /// Whether the core weighs the save candidate waiting from an earlier
    /// submit against this event.
    let weighsPendingCandidate: Bool

    /// Whether the event opens Ohm's popup or moves or answers it, which
    /// only the person's own input may do: none counts while an agent's
    /// input is on its way to the page.
    let drivesPopup: Bool

    /// Whether a message of this event has the fields it needs and none it
    /// must not carry.
    let accepts: @Sendable (BrowserCredentialFormFields) -> Bool

    // MARK: - Initializers

    private init(
        name: String, captureEvent: CredentialCaptureEvent?, closesFillWhenRefused: Bool = false,
        weighsPendingCandidate: Bool = false, drivesPopup: Bool = false,
        accepts: @escaping @Sendable (BrowserCredentialFormFields) -> Bool
    ) {
        self.name = name
        self.captureEvent = captureEvent
        self.closesFillWhenRefused = closesFillWhenRefused
        self.weighsPendingCandidate = weighsPendingCandidate
        self.drivesPopup = drivesPopup
        self.accepts = accepts
    }

    /// The event the content script names; an event this build does not know
    /// fails to decode.
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let event = Self.all.first(where: { $0.name == name }) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown form event \(name)")
        }
        self = event
    }

    // MARK: - Actions - Identity

    static func == (lhs: BrowserCredentialFormEvent, rhs: BrowserCredentialFormEvent) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}
