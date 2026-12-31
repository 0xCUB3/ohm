import Foundation

/// The text field that typing at a control is meant for: itself, the field it is part of, or the only one in it. Nil
/// for anything else, since giving a control the keyboard can take a click, and a click on a button presses it.
public struct ComputerTypingField<Element> {
    // MARK: - Variables

    public let element: Element?

    // MARK: - Initializers

    public init(
        for control: Element, role: (Element) -> String?, isEditable: (Element) -> Bool,
        parent: (Element) -> Element?, children: (Element) -> [Element]
    ) {
        var above: Element? = control
        for _ in 0..<24 {
            guard let current = above, let role = role(current), role != "AXWindow" else { break }
            // A label in a button stands for the button.
            if ComputerPressRole.contains(role) {
                element = nil
                return
            }
            if isEditable(current) {
                element = current
                return
            }
            above = parent(current)
        }
        var (level, found) = ([control], [Element]())
        for _ in 0..<4 {
            level = level.flatMap { children($0).prefix(40) }
            // Too much to be one field with its parts.
            guard level.count <= 80 else {
                element = nil
                return
            }
            found += level.filter(isEditable)
            level.removeAll(where: isEditable)
        }
        element = found.count == 1 ? found[0] : nil
    }

    // MARK: - Actions

    /// Whether a click that lands on `hit` goes to `field`: on the field, on a part of it that does nothing of its own,
    /// or on the editable control around it. Anything else lies over the field.
    public static func takesClick(
        on hit: Element, for field: Element, isSame: (Element, Element) -> Bool, role: (Element) -> String?,
        isEditable: (Element) -> Bool, isPressable: (Element) -> Bool, parent: @escaping (Element) -> Element?
    ) -> Bool {
        func lineage(_ element: Element) -> some Sequence<Element> { sequence(first: element, next: parent).prefix(24) }
        for current in lineage(hit) {
            // A text field can list a press that only gives it the keyboard. Of anything else, the field itself included,
            // it does what it says.
            if isPressable(current), !ComputerTextRole.contains(role(current)) { return false }
            if isSame(current, field) { return true }
            if ComputerPressRole.contains(role(current)) { return false }
            if isEditable(current) { return lineage(field).contains { isSame($0, current) } }
        }
        return false
    }

    /// Whether `element` is a password field or anywhere in one, whatever lies between them.
    public static func isSecured(
        _ element: Element, role: (Element) -> String?, isSecure: (Element) -> Bool,
        parent: @escaping (Element) -> Element?
    ) -> Bool {
        for current in sequence(first: element, next: parent).prefix(64) {
            if isSecure(current) { return true }
            if role(current) == "AXWindow" { return false }
        }
        return false
    }

    /// The text field `element` is, or is an inert part of.
    public static func around(
        _ element: Element, role: (Element) -> String?, isEditable: (Element) -> Bool,
        parent: @escaping (Element) -> Element?
    ) -> Element? {
        for current in sequence(first: element, next: parent).prefix(24) {
            let role = role(current)
            if role == "AXWindow" || ComputerPressRole.contains(role) { return nil }
            if isEditable(current) { return current }
        }
        return nil
    }
}

/// How much text a field holds, and how much of it is selected, by what it says.
public struct ComputerFieldText: Sendable {
    // MARK: - Variables

    /// Nil when the field doesn't say.
    public let length: Int?
    private let selected: Int?

    /// Whether all of it is selected. Nil when the field doesn't say.
    public var isAllSelected: Bool? {
        guard let length else { return nil }
        return length == 0 ? true : selected.map { $0 >= length }
    }

    // MARK: - Initializers

    /// `count` is what the field says its length is. Not every field does, while one with a `value` shows it.
    public init(count: Int?, value: String?, selected: Int?) {
        length = count.flatMap { $0 > 0 ? $0 : nil } ?? value?.utf16.count ?? count
        self.selected = selected
    }
}

/// Native controls that take text.
public enum ComputerTextRole {
    public static let all: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    public static func contains(_ role: String?) -> Bool { role.map(all.contains) ?? false }
}

/// Controls that a click sets off.
public enum ComputerPressRole {
    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
        "AXDisclosureTriangle", "AXTabButton",
    ]

    public static func contains(_ role: String?) -> Bool { role.map(roles.contains) ?? false }
}
