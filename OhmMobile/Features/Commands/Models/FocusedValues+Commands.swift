import SwiftUI

extension FocusedValues {
    /// The window the hardware keyboard's commands act on.
    @Entry var mobileBrowserCommandContext: MobileBrowserCommandContext?
}

extension EnvironmentValues {
    /// Opens an address in the window's private browsing, which the window
    /// scene owns; nil inside private browsing itself.
    @Entry var mobileOpenInPrivateBrowsing: (@MainActor (URL) -> Void)? = nil
}
