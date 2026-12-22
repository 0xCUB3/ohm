import SwiftUI

/// Reload, in every place a window shows it: reloads on a click, stops while
/// the page loads, and offers the ways to reload on a press and hold or a
/// right-click, as Back and Forward offer their pages.
struct BrowserReloadButton: View {
    // MARK: - Variables

    let model: BrowserRootModel
    let symbolSize: CGFloat
    let frameSize: CGSize

    private var page: BrowserPage? { model.selectedSpaceIsLocked ? nil : model.pages.activePage }

    var body: some View {
        let loading = page?.live.isLoading == true
        Menu {
            BrowserReloadMenuContent(model: model)
        } label: {
            Label(loading ? "Stop Loading" : "Reload", systemImage: loading ? "xmark" : "arrow.clockwise")
        } primaryAction: {
            model.chrome.dismissCommandPalette()
            model.pages.reloadOrStop()
        }
        .font(.system(size: symbolSize, weight: .medium))
        .frame(width: frameSize.width, height: frameSize.height)
        .labelStyle(.iconOnly)
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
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
