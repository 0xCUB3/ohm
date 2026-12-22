import SwiftUI

struct BrowserRootView: View {
    private let transientBrowsing: BrowserTransientBrowsingCoordinator
    private let shortcuts: BrowserShortcutStore?
    private let persistSidebarWidth: @MainActor (Double) -> Void

    @State private var model: BrowserRootModel
    @State private var storedSidebarWidth: Double

    private var extensionSpace: SpaceModel? { WebKitExtensionActions(model: model).space }

    init(
        browser: BrowserStore,
        pages: BrowserPagePool,
        chrome: BrowserChromeState,
        transientBrowsing: BrowserTransientBrowsingCoordinator,
        spaceAccess: BrowserSpaceAccessController,
        windowState: BrowserWindowStateStore? = nil,
        startupBehavior: StartupBehavior = .showStartPage,
        shortcuts: BrowserShortcutStore? = nil,
        initialSidebarWidth: Double? = nil,
        persistSidebarWidth: @escaping @MainActor (Double) -> Void =
            BrowserRootSidebarWidthPersistence.write
    ) {
        self.transientBrowsing = transientBrowsing
        self.shortcuts = shortcuts
        self.persistSidebarWidth = persistSidebarWidth
        let fallbackWidth =
            initialSidebarWidth.map { CGFloat($0) }
            ?? BrowserRootSidebarWidthPersistence.read()
        let resolvedWidth = windowState?.sidebarWidth ?? Double(fallbackWidth)
        _storedSidebarWidth = State(initialValue: resolvedWidth)
        _model = State(
            initialValue: BrowserRootModel(
                browser: browser,
                pages: pages,
                chrome: chrome,
                spaceAccess: spaceAccess,
                windowState: windowState,
                startupBehavior: startupBehavior,
                persistedSidebarWidth: CGFloat(resolvedWidth)
            )
        )
    }

    var body: some View {
        OrbitMacShellView(
            model: model,
            transientBrowsing: transientBrowsing,
            shortcuts: shortcuts
        )
        .preferredColorScheme(BrowserDeviceAppearanceStore.shared.colorScheme)
        .modifier(
            BrowserRootLifecycleModifier(
                model: model,
                storedSidebarWidth: $storedSidebarWidth,
                persistSidebarWidth: persistSidebarWidth
            )
        )
        .environment(model.extensionSidePanel)
        .onChange(of: model.isPrepared && !model.pages.showsOnlyNativeContent) { _, showsWeb in
            if showsWeb { model.prepareDeferredContentBlocking() }
        }
        // The shown Space's icons are there before any of its pages is.
        .task(id: extensionSpace?.id) {
            if let extensionSpace { model.browser.core.engines.macExtensions?.list(extensionSpace) }
        }
        .modifier(BrowserExtensionSidePanelRegistration(host: model.extensionSidePanel, pages: model.pages))
        .modifier(BrowserPopupWindowPresentation(pages: model.pages))
        .modifier(BrowserRootWindowTitle(model: model))
        .modifier(BrowserRootWindowCommands(model: model, shortcuts: shortcuts))
    }
}

private struct BrowserRootWindowCommands: ViewModifier {
    let model: BrowserRootModel
    let shortcuts: BrowserShortcutStore?
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        content.environment(
            \.browserWindowCommands,
            BrowserWindowCommands(
                actions: model.commandActions(windows: windows, layoutDirection: layoutDirection),
                shortcuts: shortcuts
            )
        )
    }
}

private struct BrowserRootWindowTitle: ViewModifier {
    let model: BrowserRootModel
    @Environment(\.browserRootStylesWindow) private var stylesWindow

    @ViewBuilder
    func body(content: Content) -> some View {
        if stylesWindow {
            content.navigationTitle(Text(verbatim: model.windowTitle))
        } else {
            content
        }
    }
}
