import Foundation

enum ProductIdentity {
    static let name = "Ohm"
    static let bundleIdentifier = "app.ohm.browser"
    static let serviceNamespace = bundleIdentifier
    static let storageDirectoryName = name
    /// Where this product's appcasts live, or nil while it publishes none, so
    /// a build never asks Ohm's own update server for updates.
    static let updateFeedBase: URL? = nil
}
