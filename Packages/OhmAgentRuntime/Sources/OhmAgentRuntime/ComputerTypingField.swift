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
}

/// Controls that a click sets off.
public enum ComputerPressRole {
    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
        "AXDisclosureTriangle", "AXTabButton",
    ]

    public static func contains(_ role: String?) -> Bool { role.map(roles.contains) ?? false }
}
