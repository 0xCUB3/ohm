import SwiftUI

extension View {
    /// Asks before `change` in the core's words, and hands it over once the
    /// person agrees.
    func confirms(
        _ change: Binding<SettingsConfirmedCommit?>, perform: @escaping (SettingsConfirmedCommit) -> Void
    ) -> some View {
        confirmationDialog(
            change.wrappedValue?.title ?? "", isPresented: .isPresent(change), titleVisibility: .visible,
            presenting: change.wrappedValue
        ) { asked in
            Button(asked.confirmTitle, role: asked.isDestructive ? .destructive : nil) { perform(asked) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: $0.message)
        }
    }
}
