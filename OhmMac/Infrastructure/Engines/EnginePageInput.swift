import Foundation

/// One piece of input an agent asks a page's engine to deliver, which
/// knows the request that carries it.
struct EnginePageInput: Sendable {
    // MARK: - Variables

    /// Whether delivering this input can start a navigation, such as a click,
    /// a key press, or typing a newline that can submit a form.
    let mayStartLoad: Bool
    private let request: @MainActor @Sendable (any EnginePages, _ pageID: UUID, _ inputID: UUID) -> Bool

    // MARK: - Initializers

    private init(
        mayStartLoad: Bool,
        request: @escaping @MainActor @Sendable (any EnginePages, UUID, UUID) -> Bool
    ) {
        self.mayStartLoad = mayStartLoad
        self.request = request
    }

    // MARK: - Actions - Input

    /// Presses and releases `button` `count` times at `point`.
    static func click(
        at point: PagePoint, button: PointerButton = .primary, count: Int = 1, modifiers: KeyModifiers = []
    ) -> Self {
        Self(mayStartLoad: true) { pages, pageID, inputID in
            pages.request(
                ClickPage(
                    pageID: pageID, inputID: inputID, point: point, button: button, count: count,
                    modifiers: modifiers))
        }
    }

    /// Moves the pointer to `point`.
    static func hover(at point: PagePoint) -> Self {
        Self(mayStartLoad: false) { pages, pageID, inputID in
            pages.request(HoverPage(pageID: pageID, inputID: inputID, point: point))
        }
    }

    /// Scrolls at viewport point (`x`, `y`) by DOM pixel deltas (`deltaX`, `deltaY`).
    static func scroll(x: Double, y: Double, deltaX: Double, deltaY: Double) -> Self {
        Self(mayStartLoad: false) { pages, pageID, inputID in
            pages.request(
                ScrollPage(
                    pageID: pageID, inputID: inputID, point: PagePoint(x: x, y: y), deltaX: deltaX, deltaY: deltaY))
        }
    }

    /// Types `text` into whatever the page has focused.
    static func type(_ text: String) -> Self {
        Self(mayStartLoad: text.contains(where: \.isNewline)) { pages, pageID, inputID in
            pages.request(TypeInPage(pageID: pageID, inputID: inputID, text: text))
        }
    }

    /// Presses and releases `key` with `modifiers` held.
    static func press(_ key: PageKey, modifiers: KeyModifiers = []) -> Self {
        Self(mayStartLoad: true) { pages, pageID, inputID in
            pages.request(PressKeyInPage(pageID: pageID, inputID: inputID, key: key, modifiers: modifiers))
        }
    }

    /// Asks `pages` to deliver the input to page `pageID` as `inputID`;
    /// false when the engine refused it.
    @MainActor func send(to pages: any EnginePages, pageID: UUID, inputID: UUID) -> Bool {
        request(pages, pageID, inputID)
    }
}
