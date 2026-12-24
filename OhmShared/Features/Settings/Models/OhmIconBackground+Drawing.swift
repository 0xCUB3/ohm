import CoreImage

/// Draws the icon on any color. The system renders an icon's glass only for
/// the icons an app ships, so Ohm keeps that rendering with the color left out
/// and puts the color back: a pixel is the drawing's red, plus twice its green
/// of the color.
extension OhmIconBackground {
    // MARK: - Static Variables

    /// Leaves the drawings' numbers as they are.
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])
    private static let drawingSide = 1024

    // MARK: - Actions - Drawing

    /// The icon as the Dock and Finder show it, inside its margin and over its
    /// shadow, `side` pixels across. `bundle` is Ohm's, which its Dock plug-in
    /// draws for too.
    func image(dark: Bool = false, side: Int = drawingSide, in bundle: Bundle = .main) -> CGImage? {
        guard let url = bundle.url(forResource: dark ? "OhmIconDark" : "OhmIconLight", withExtension: "png"),
            let drawing = CIImage(contentsOf: url, options: [.colorSpace: NSNull()])
        else { return nil }
        let color = dark ? tab : ground
        func channel(_ component: Double) -> CIVector { CIVector(x: 1, y: 2 * component, z: 0, w: 0) }
        let icon =
            drawing
            .applyingFilter(
                "CILanczosScaleTransform", parameters: [kCIInputScaleKey: Double(side) / Double(Self.drawingSide)]
            )
            .applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": channel(color.x), "inputGVector": channel(color.y),
                    "inputBVector": channel(color.z),
                ])
        return Self.context.createCGImage(
            icon, from: CGRect(x: 0, y: 0, width: side, height: side), format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
