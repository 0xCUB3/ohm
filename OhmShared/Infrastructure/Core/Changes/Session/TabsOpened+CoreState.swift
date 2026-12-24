import Foundation

extension TabsOpened {
    /// Opening changes no state of its own: the tabs arrive in the
    /// `TabsChanged` before it.
    @MainActor func apply(to state: CoreState) {}
}
