import SwiftUI

/// A button in or beside the address field, as Safari draws its own: quiet until the pointer reaches it, with a soft
/// fill that deepens while it's pressed.
struct BrowserFieldButtonStyle: ButtonStyle {
    // MARK: - Types

    private struct Face: View {
        let configuration: Configuration
        let size: CGSize
        let isQuiet: Bool
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            let isLit = isEnabled && (isHovered || configuration.isPressed)
            configuration.label
                .foregroundStyle(isLit || !isQuiet ? .primary : .secondary)
                .opacity(isEnabled ? 1 : 0.4)
                .frame(width: size.width, height: size.height)
                .background {
                    if isQuiet {
                        Capsule().fill(.primary.opacity(isLit ? configuration.isPressed ? 0.16 : 0.08 : 0))
                    } else if isLit {
                        // Inside the edge of its glass, which lights up itself for a press.
                        Capsule().fill(OrbitTokens.hoverFill(for: colorScheme))
                            .padding(.horizontal, 3).padding(.vertical, 4)
                    }
                }
                .contentShape(.capsule)
                .onHover { isHovered = $0 }
        }
    }

    // MARK: - Static Variables

    /// A button beside the window's own, which `OrbitTabStripSurface` puts in glass as the window toolbar does. Before
    /// macOS 26 it has no glass, and is as quiet as the field's.
    static var titlebar: Self {
        let size = CGSize(width: OrbitTokens.titlebarControlSize, height: OrbitTokens.titlebarControlSize)
        if #available(macOS 26, *) { return Self(symbolSize: 17, size: size, isQuiet: false) }
        return Self(symbolSize: 14, size: size)
    }

    // MARK: - Variables

    var symbolSize: CGFloat = 13
    var size = CGSize(width: 24, height: 24)
    var isQuiet = true

    // MARK: - Body

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, size: size, isQuiet: isQuiet)
            .font(.system(size: symbolSize, weight: .medium))
    }
}

/// Reload, in every place a window shows it: reloads on a click, stops while
/// the page loads, and offers the ways to reload on a press and hold or a
/// right-click, as Back and Forward offer their pages.
struct BrowserReloadButton: View {
    // MARK: - Variables

    let model: BrowserRootModel
    var style = BrowserFieldButtonStyle()

    private var page: BrowserPage? { model.selectedSpaceIsLocked ? nil : model.pages.activePage }

    var body: some View {
        let loading = page?.showsLoading == true
        Menu {
            BrowserReloadMenuContent(model: model)
        } label: {
            Label(loading ? "Stop Loading" : "Reload", systemImage: loading ? "xmark" : "arrow.clockwise")
        } primaryAction: {
            model.chrome.dismissCommandPalette()
            model.pages.reloadOrStop()
        }
        .contentTransition(.symbolEffect(.replace))
        .labelStyle(.iconOnly)
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(style)
        .contextMenu { BrowserReloadMenuContent(model: model) }
        .disabled(page == nil)
        .help(loading ? "Stop Loading" : "Reload")
    }
}

/// The ways to reload the window's page: the commands that do, then the
/// engines it can use.
private struct BrowserReloadMenuContent: View {
    // MARK: - Variables

    let model: BrowserRootModel
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let actions = model.commandActions(windows: windows, layoutDirection: layoutDirection)
        Group {
            ForEach([ShortcutCommand.reloadPage, .reloadFromOrigin], id: \.self) { command in
                Button {
                    _ = actions.perform(command)
                } label: {
                    Label(String(localized: command.title), systemImage: command.symbol)
                }
                .disabled(!actions.canPerform(command))
            }
            if let page = model.pages.activePage, !page.corePage.engineRows.isEmpty {
                Divider()
                BrowserEngineMenuRows(page: page)
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// The rows for the engine a page and its site use, inside any menu that
/// offers them. The core makes them; see `PageEngineMenu`.
struct BrowserEngineMenuRows: View {
    // MARK: - Variables

    let page: BrowserPage

    var body: some View {
        let _ = page.engineChoiceRevision
        ForEach(page.corePage.engineRows) { row in
            if let isOn = row.isOn {
                Toggle(isOn: Binding(get: { isOn }, set: { _ in page.choose(row.choice) })) {
                    Label(row.title, systemImage: row.symbol)
                }
            } else {
                Button(row.title, systemImage: row.symbol) { page.choose(row.choice) }
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// Names the page's engine beside its address while it is not the one new
/// pages open on, and offers the way back.
struct BrowserEngineIndicator: View {
    // MARK: - Variables

    let page: BrowserPage

    var body: some View {
        if let engine = page.corePage.unusualEngine {
            Menu {
                BrowserEngineMenuRows(page: page)
            } label: {
                Text(engine.title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(engine.pageDescription)
            .accessibilityLabel(Text(engine.pageDescription))
        }
    }
}
