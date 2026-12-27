import SwiftUI

extension FolderStateModel {
    // MARK: - Actions

    /// The color of the folder's symbol in a sidebar: its own, or the Space's where it has none. On a dark ground it is
    /// brighter in its own hue, and lighter once that is at its brightest.
    func tint(in space: SpaceModel, _ environment: EnvironmentValues) -> Color {
        let tint =
            color.flatMap { color in
                color.matches(.folderDefault)
                    ? nil : Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
            } ?? space.settings.accent.color(with: environment.ohmAccent)
        guard environment.colorScheme == .dark else { return tint }
        let color = tint.resolve(in: environment)
        let least: Float = 0.24
        let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
        guard luminance < least else { return Color(color) }
        let brightest = max(color.linearRed, color.linearGreen, color.linearBlue)
        let gain = brightest > 0 ? min(least / luminance, 1 / brightest) : 1
        let white = max(0, (least - luminance * gain) / (1 - luminance * gain))
        func channel(_ value: Float) -> Double { Double(value * gain * (1 - white) + white) }
        return Color(
            .sRGBLinear, red: channel(color.linearRed), green: channel(color.linearGreen),
            blue: channel(color.linearBlue), opacity: Double(color.opacity))
    }
}
