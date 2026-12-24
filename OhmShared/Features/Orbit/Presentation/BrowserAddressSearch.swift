import Foundation

/// An address or a search being typed.
struct BrowserAddressSearch: Equatable, Sendable {
    // MARK: - Variables

    /// The address of the page on screen, empty when it has none.
    let address: String
    /// What the person typed, or nothing while the address stands as it was.
    private(set) var typed: String?
    let opensNewTab: Bool
    /// Whether the words came from an unsent prompt, which closing the search
    /// gives them back to.
    let carriesPrompt: Bool
    var isFocused = true
    /// Whether the words were handed over to be opened.
    var isSubmitted = false

    var text: String { typed ?? address }

    /// Whether the field selects the whole address, so typing replaces it.
    var selectsAddress: Bool { typed == nil && !address.isEmpty }

    // MARK: - Initializers

    init(address: String, typed: String? = nil, opensNewTab: Bool = false, carriesPrompt: Bool = false) {
        self.address = address
        self.typed = typed
        self.opensNewTab = opensNewTab
        self.carriesPrompt = carriesPrompt
    }

    // MARK: - Mutators

    mutating func type(_ text: String) {
        guard text != self.text else { return }
        typed = text
        isSubmitted = false
    }
}
