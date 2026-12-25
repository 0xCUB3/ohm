import CoreGraphics
import Foundation

/// Finds what a picture of an app's window must not show: passwords, card numbers and their codes, as the pictures of
/// pages find them.
extension ComputerScreen {
    // MARK: - Actions

    /// Where in `window` they are, or nil when it didn't say everything in time, and so no picture of it is safe.
    public func secretFrames(in window: Element, limit: Duration = .seconds(1.5)) -> [CGRect]? {
        guard let bounds = read(window)?.frame else { return nil }
        let deadline = ContinuousClock.now + limit
        var secrets: [CGRect] = []
        var queue = [window]
        while let element = queue.popLast() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
            // An unreadable element can't be cleared as secret-free.
            guard let reading = read(element) else { return nil }
            // What is out of sight is in no picture.
            guard reading.frame.map({ $0.isEmpty || $0.intersects(bounds) }) ?? true else {
                continue
            }
            if isSecret(reading, element) {
                guard let frame = reading.frame, !frame.isEmpty else { return nil }
                secrets.append(frame)
            } else {
                queue += reading.children
            }
        }
        return secrets
    }

    private func isSecret(_ reading: ComputerReading<Element>, _ element: Element) -> Bool {
        if reading.isSecure { return true }
        let isField = ["AXTextField", "AXTextArea", "AXComboBox"].contains(reading.role)
        guard isField || reading.role == "AXStaticText" else { return false }
        let value = reading.value ?? value(of: element) ?? ""
        guard !value.isEmpty else { return false }
        return ComputerCardNumber.isIn(value) || isField && ComputerCardNumber.isAskedFor(by: reading.name ?? "")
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

    /// Whether `text` holds 13 to 19 digits that pass the check every card number does.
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
