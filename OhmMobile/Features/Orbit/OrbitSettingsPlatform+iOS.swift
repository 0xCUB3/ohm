import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit-backed platform services shared by Settings panes on iOS and iPadOS.
enum OrbitSettingsPlatform {
    // MARK: - Actions - Images

    static func image(_ data: Data) -> Image? { UIImage(data: data).map(Image.init(uiImage:)) }

    // MARK: - Actions - Pasteboard

    static func copyToPasteboard(_ value: String) {
        UIPasteboard.general.string = value
    }

    /// Copies a secret for two minutes.
    static func copySecret(_ value: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: value]], options: [.expirationDate: Date.now.addingTimeInterval(120)])
    }
}
