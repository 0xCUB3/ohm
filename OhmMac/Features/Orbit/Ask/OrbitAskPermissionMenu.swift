import OhmCore
import SwiftUI

/// How far Ask goes on its own, in sight of the prompt and one click from it. It is the folder's own choice where it has
/// one, and else Settings', which holds for every chat on this Mac. A task under way follows it from its next action.
struct OrbitAskPermissionMenu: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID?
    let folder: AskFolder

    private var own: TrustDialMode? { folder.path == nil ? nil : ask.entry(of: folder).settings.dial }
    private var dial: Binding<TrustDialMode> {
        Binding(
            get: { chatID.map(ask.dial) ?? own ?? ask.trust.dial },
            set: { chosen in
                guard own != nil, let path = folder.path else {
                    ask.trust.dial = chosen
                    return
                }
                var settings = ask.entry(of: folder).settings
                settings.dial = chosen
                ask.keep(settings, for: path)
            })
    }

    // MARK: - Body

    var body: some View {
        Menu {
            Section(own == nil ? String(localized: "On This Mac") : ask.name(of: folder)) {
                Picker("Agent permissions", selection: dial) {
                    ForEach(TrustDialMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.symbolName).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label("Agent permissions", systemImage: dial.wrappedValue.symbolName).labelStyle(.iconOnly)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityValue(dial.wrappedValue.title)
        .help(dial.wrappedValue.subtitle)
        .accessibilityIdentifier("orbit-ask-permission-menu")
    }
}
