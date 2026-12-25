import SwiftUI
import UIKit

/// Lists the shown Space's enabled extensions and Manage Extensions inside the
/// iPhone and iPad page menu, matching Safari's layout.
struct OrbitMobileExtensionsMenuSection: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel

    private var space: SpaceModel? {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked ? nil : model.browser.shownSpace
    }

    private var extensions: BrowserExtensions? {
        model.browser.core.engines.browserExtensions
    }

    // MARK: - Body

    var body: some View {
        if let space, let extensions {
            let enabled = extensions.installed(in: space).filter(\.enabled)
            Section("Extensions") {
                ForEach(enabled) { item in
                    OrbitMobileExtensionMenuButton(item: item, model: model, extensions: extensions, space: space)
                }
                Button("Manage Extensions…", systemImage: "puzzlepiece.extension") {
                    model.openSettings(section: .extensions)
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }
}

/// An extension as an item of a menu, which runs it on the shown page.
struct OrbitMobileExtensionMenuButton: View {
    let item: InstalledExtension
    let model: MobileBrowserRootModel
    let extensions: BrowserExtensions
    let space: SpaceModel

    var body: some View {
        let action = extensions.action(of: item, in: model.pages, space: space)
        Button {
            extensions.perform(item, in: model.pages, space: space)
        } label: {
            Label {
                Text(verbatim: item.name)
                if !action.badge.isEmpty {
                    Text(verbatim: action.badge)
                }
            } icon: {
                if let icon = action.icon {
                    Image(uiImage: Self.menuIcon(icon)).renderingMode(.original)
                } else {
                    Image(systemName: "puzzlepiece.extension")
                }
            }
        }
        .disabled(!action.isEnabled)
    }

    /// Resizes an extension's artwork to standard menu icon dimensions so
    /// UIKit does not render it oversized in a pull-down menu.
    private static func menuIcon(_ image: UIImage) -> UIImage {
        let target = CGSize(width: 24, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            let aspect = min(target.width / max(image.size.width, 1), target.height / max(image.size.height, 1))
            let size = CGSize(width: image.size.width * aspect, height: image.size.height * aspect)
            let origin = CGPoint(x: (target.width - size.width) / 2, y: (target.height - size.height) / 2)
            image.draw(in: CGRect(origin: origin, size: size))
        }
    }
}

/// Preloads the shown Space's extension list and icons so they are ready
/// before the person taps the page menu.
struct OrbitMobileExtensionsPreloader: ViewModifier {
    let model: MobileBrowserRootModel

    private var space: SpaceModel? {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked ? nil : model.browser.shownSpace
    }

    func body(content: Content) -> some View {
        content
            .task(id: space?.id) {
                guard let space, let extensions = model.browser.core.engines.browserExtensions else { return }
                extensions.list(space)
                for item in extensions.installed(in: space) where item.enabled {
                    await extensions.loadIcon(of: item, in: space)
                }
            }
            .task(id: space.flatMap { model.browser.core.engines.browserExtensions?.installed(in: $0).map(\.id) }) {
                guard let space, let extensions = model.browser.core.engines.browserExtensions else { return }
                for item in extensions.installed(in: space) where item.enabled {
                    await extensions.loadIcon(of: item, in: space)
                }
            }
    }
}
