import SwiftUI
import UIKit

/// Gives the window its appearance, or the system's when there is none.
///
/// SwiftUI's own way to do so also fixes the color of the status bar, which
/// then stays white over a white page. Left alone it follows what is under it.
struct MobileWindowAppearance: UIViewRepresentable {
    // MARK: - Types

    final class Anchor: UIView {
        var style = UIUserInterfaceStyle.unspecified {
            didSet { window?.overrideUserInterfaceStyle = style }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }

    // MARK: - Variables

    let colorScheme: ColorScheme?

    // MARK: - UIViewRepresentable

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        updateUIView(anchor, context: context)
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        anchor.style = UIUserInterfaceStyle(colorScheme)
    }
}
