import Foundation

enum ProductIdentity {
    static let name = "Ohm"
    static let bundleIdentifier = "app.ohm.browser"
    static let serviceNamespace = bundleIdentifier
    static let storageDirectoryName = name
    /// Where this product's signed Sparkle appcasts live.
    static let updateFeedBase: URL? = URL(string: "https://raw.githubusercontent.com/0xCUB3/ohm/updates/")
}
