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
            if isSame(current, field) { return true }
            if ComputerPressRole.contains(role(current)) { return false }
            if isEditable(current) { return lineage(field).contains { isSame($0, current) } }
            if isPressable(current) { return false }
        }
        return false
    }
}

/// Controls that a click sets off.
public enum ComputerPressRole {
    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
        "AXDisclosureTriangle", "AXTabButton",
    ]

    public static func contains(_ role: String?) -> Bool { role.map(roles.contains) ?? false }
}
