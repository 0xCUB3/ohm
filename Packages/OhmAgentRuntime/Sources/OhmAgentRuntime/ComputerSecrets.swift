import CoreGraphics
import Foundation

/// What a screenshot redaction scan needs from one AX element.
public struct ComputerSecretElement<Element> {
    public let role: String
    public let name: String?
    public let value: String?
    public let isSecure: Bool
    public let frame: CGRect?
    public let children: [Element]

    public init(
        role: String, name: String? = nil, value: String? = nil, isSecure: Bool, frame: CGRect?, children: [Element]
    ) {
        self.role = role
        self.name = name
        self.value = value
        self.isSecure = isSecure
        self.frame = frame
        self.children = children
    }
}

/// Finds what a picture of an app's window must cover: passwords, card numbers and their codes.
/// One unreadable element never blocks the whole picture; only a known secret with no frame fails closed.
public enum ComputerSecrets {
    // MARK: - Actions

    /// Frames inside `window` to paint over. When the window exposes no readable AX tree at all, returns `[]`
    /// (callers already refuse password managers and system security prompts before capture).
    public static func secretFrames<Element>(
        in window: Element,
        limit: Duration = .seconds(1.0),
        read: (Element) -> ComputerSecretElement<Element>?,
        readValue: (Element) -> String?
    ) -> [CGRect]? {
        guard let root = read(window), let bounds = root.frame else { return [] }
        let deadline = ContinuousClock.now + limit
        var secrets: [CGRect] = []
        var queue = root.children
        while let element = queue.popLast() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { break }
            // Skip a single unreadable element rather than blocking the picture.
            guard let reading = read(element) else { continue }
            if let frame = reading.frame, !frame.isEmpty, !frame.intersects(bounds) { continue }
            if isSecret(reading, element, readValue: readValue) {
                guard let frame = reading.frame, !frame.isEmpty else { return nil }
                secrets.append(frame)
            } else {
                queue += reading.children
            }
        }
        return secrets
    }

    private static func isSecret<Element>(
        _ reading: ComputerSecretElement<Element>, _ element: Element, readValue: (Element) -> String?
    ) -> Bool {
        if reading.isSecure { return true }
        let isField = ["AXTextField", "AXTextArea", "AXComboBox"].contains(reading.role)
        guard isField || reading.role == "AXStaticText" else { return false }
        let value = reading.value ?? readValue(element) ?? ""
        guard !value.isEmpty else { return false }
        return ComputerCardNumber.isIn(value) || (isField && ComputerCardNumber.isAskedFor(by: reading.name ?? ""))
    }
}

/// How a card number and its code look, and what a field for one is called.
enum ComputerCardNumber {
    // MARK: - Actions

    static func isAskedFor(by name: String) -> Bool {
        name.lowercased().contains(
            /card.?(number|num|no\b)|credit card|debit card|cvv|cvc|\bcsc\b|security.?code|card.?code|verification.?(code|value)/
        )
    }

    /// Whether `text` holds 13 to 19 digits that pass the Luhn check.
    static func isIn(_ text: String) -> Bool {
        text.matches(of: /\d[\d \-\u{A0}]{11,22}\d/).contains { run in
            let digits = run.output.compactMap(\.wholeNumberValue)
            guard (13...19).contains(digits.count), digits.contains(where: { $0 != 0 }) else { return false }
            let sum = digits.reversed().enumerated().reduce(0) { sum, digit in
                let doubled = digit.offset.isMultiple(of: 2) ? digit.element : digit.element * 2
                return sum + (doubled > 9 ? doubled - 9 : doubled)
            }
            return sum.isMultiple(of: 10)
        }
    }
}
