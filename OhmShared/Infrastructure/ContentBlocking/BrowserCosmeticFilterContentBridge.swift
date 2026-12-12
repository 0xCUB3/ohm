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
    /// Starts the element picker in the top document with `options`: the
    /// colour its highlight takes and whether it starts from what the person
    /// last right-clicked. Answers whether it started.
    static let pickBody = "return globalThis.__ohmCosmetics?.pick(options) ?? false;"
    /// Gives the running picker one of the bar's commands, `command`.
    static let pickerCommandBody = "globalThis.__ohmCosmetics?.command(command); return true;"

    static let source: String = ContentBridge.cosmeticFilter.script().source

    // MARK: - Actions - Options

    /// What `pickBody` passes the picker: Ohm's accent, which outlines what
    /// the person points at as it tints the bar's Block button, and whether
    /// it starts from what they last right-clicked.
    static func pickerOptions(fromContextMenu: Bool) -> [String: Any] {
        [
            "accent": "rgb(99 102 241)",
            "fromContextMenu": fromContextMenu,
        ]
    }
}
