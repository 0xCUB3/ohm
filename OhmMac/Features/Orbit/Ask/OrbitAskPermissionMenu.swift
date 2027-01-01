import OhmCore
import SwiftUI

/// How far Ask goes on its own, in sight of the prompt and one click from it. Always edits one unambiguous scope:
/// the folder override when active, or this Mac's default otherwise.
struct OrbitAskPermissionMenu: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID?
    let folder: AskFolder
    var onClose: (() -> Void)? = nil

    @State private var showsModes = false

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
        Button {
            showsModes.toggle()
        } label: {
            Label(AgentTerminology.shared.permissions, systemImage: dial.wrappedValue.symbolName).labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .ohmPopover(isPresented: $showsModes, arrowEdge: .top) { modes }
        .onChange(of: showsModes) { wasShown, isShown in
            if wasShown, !isShown { onClose?() }
        }
        .accessibilityValue(dial.wrappedValue.title)
        .help(dial.wrappedValue.subtitle)
        .accessibilityIdentifier("orbit-ask-permission-menu")
    }

    private var modes: some View {
        OrbitFlyoutPicker<TrustDialMode>(
            heading: own == nil ? Text("On This Mac") : Text(verbatim: ask.name(of: folder)),
            choices: TrustDialMode.allCases.map { .init(value: $0, title: $0.title, symbol: $0.symbolName) },
            selection: dial.wrappedValue,
            onSelect: { dial.wrappedValue = $0 },
            onReset: own == nil ? nil : { reset() })
    }

    // MARK: - Actions

    /// Has the folder go by this Mac's default again.
    private func reset() {
        guard let path = folder.path else { return }
        var settings = ask.entry(of: folder).settings
        settings.dial = nil
        ask.keep(settings, for: path)
    }
}
