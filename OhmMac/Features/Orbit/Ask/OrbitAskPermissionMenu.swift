import OhmCore
import SwiftUI

/// How far Ask goes on its own, in sight of the prompt and one click from it. Always edits one unambiguous scope:
/// the folder override when active, or this Mac's default otherwise.
struct OrbitAskPermissionMenu: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID?
    let folder: AskFolder

    private var own: TrustDialMode? { folder.path == nil ? nil : ask.entry(of: folder).settings.dial }
    private var dial: Binding<TrustDialMode> {
        Binding(
            get: { own ?? ask.trust.dial },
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
            if own != nil, let path = folder.path {
                Divider()
                Button {
                    var settings = ask.entry(of: folder).settings
                    settings.dial = nil
                    ask.keep(settings, for: path)
                } label: {
                    Label("Reset to Default", systemImage: "arrow.uturn.backward")
                }
                .labelStyle(.titleAndIcon)
            }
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
