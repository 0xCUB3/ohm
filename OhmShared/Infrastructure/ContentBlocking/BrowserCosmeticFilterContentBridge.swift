import Foundation

/// The content bridge that hides what the content filter hides in a page's
/// documents beyond what the page's engine blocks, and runs the element picker
/// in the top document. The canonical JavaScript source lives in `OhmKernel` so
/// every platform and engine runs the same script.
@MainActor
enum BrowserCosmeticFilterContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = ContentBridge.cosmeticFilter.handlerName

    /// Applies an answer, `answer`, in the document that asked.
    static let applyBody = "globalThis.__ohmCosmetics?.apply(answer); return true;"
    /// Has the document ask again, once the core has a new filter.
    static let refreshBody = "globalThis.__ohmCosmetics?.refresh(); return true;"
    /// Starts the element picker in the top document with `options`: the
    /// colour its highlight takes and whether it starts from what the person
    /// last right-clicked. Answers whether it started.
    static let pickBody = "return globalThis.__ohmCosmetics?.pick(options) ?? false;"
    /// Gives the running picker one of the bar's commands, `command`, about
    /// what `selector` hides when it is not empty.
    static let pickerCommandBody = "globalThis.__ohmCosmetics?.command(command, selector || null); return true;"

    /// Says what each of `selectors` hides in the document, as JSON.
    static let describeBody = "return globalThis.__ohmCosmetics?.describe(selectors) ?? \"[]\";"
    /// Shows what `selectors` hide in the document again, and answers whether
    /// all of it shows.
    static let revealBody = """
        const cosmetics = globalThis.__ohmCosmetics;
        return !!cosmetics && selectors.map((selector) => cosmetics.reveal(selector)).every(Boolean);
        """

    /// Only the base runs at document start, including in subframes. A core
    /// without the section boundary already installs the complete bridge.
    private static let sections: (base: String, picker: String) = {
        let script = ContentBridge.cosmeticFilter.script().source
        guard let boundary = script.range(of: "\n/*__OHM_ELEMENT_PICKER__*/\n", options: .literal) else {
            return (script, "")
        }
        return (String(script[..<boundary.lowerBound]), String(script[boundary.upperBound...]))
    }()
    static let source = sections.base
    static let pickerSource = sections.picker

    // MARK: - Actions - Options

    /// What `pickBody` passes the picker: Ohm's accent, which outlines what
    /// the person points at, and whether it starts from what they last
    /// right-clicked.
    static func pickerOptions(fromContextMenu: Bool) -> [String: Any] {
        [
            "accent": "rgb(99 102 241)",
            "fromContextMenu": fromContextMenu,
        ]
    }
}
