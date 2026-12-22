import OhmCore
import SwiftUI

/// How far Ask goes on its own, in sight of the prompt and one click from it. It is Settings' own choice, so it holds
/// for every chat on this Mac, and a task under way follows it from its next action.
struct OrbitAskPermissionMenu: View {
    // MARK: - Variables

    @Bindable var ask: AskSessionStore

    // MARK: - Body

    var body: some View {
        Menu {
            Section("On This Mac") {
                Picker("Agent permissions", selection: $ask.trust.dial) {
                    ForEach(TrustDialMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("Agent permissions", systemImage: ask.trust.dial.symbolName).labelStyle(.iconOnly)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityValue(ask.trust.dial.title)
        .help(ask.trust.dial.subtitle)
        .accessibilityIdentifier("orbit-ask-permission-menu")
    }
}
