// Writes what follows from Ohm.icon, the one source of Ohm's icon: the same icon
// on each other background OhmIconBackground lists, the two drawings Ohm colors
// at runtime, and the desktop interface's pictures. Run it from the repository:
//
//   swiftc -O -parse-as-library Scripts/render-app-icons.swift \
//     OhmShared/Features/Settings/Models/OhmIconBackground.swift -o /tmp/render-app-icons && /tmp/render-app-icons

import AppKit

@main
struct AppIconRenderer {
    // MARK: - Static Variables

    static let icons = URL(filePath: "OhmShared/Resources/OhmIcon")
    static let desktop = URL(filePath: "OhmDesktop/ui/app/src/shell")
    /// The Mac's icon canvas and the tile inside its margin.
    static let canvas = 1024
    static let tile = 824

    // MARK: - Actions - Icons

    static func main() throws {
        for background in OhmIconBackground.all.dropFirst() { try writeIcon(background) }
        for (rendition, name) in [("Default", "Light"), ("Dark", "Dark")] {
            try write(drawing(rendition), to: icons.appending(path: "OhmIcon\(name).png"))
            let picture = desktop.appending(path: "ohm-\(name.lowercased()).png")
            try export(OhmIconBackground.ember, rendition, side: 256, to: picture)
        }
    }

    /// Ohm.icon again, on another background.
    static func writeIcon(_ background: OhmIconBackground) throws {
        func spelled(_ color: SIMD3<Double>) -> String {
            String(format: "srgb:%.5f,%.5f,%.5f", color.x, color.y, color.z)
        }
        let source = icons.appending(path: "Ohm.icon")
        let icon = icons.appending(path: "\(background.name).icon")
        try? FileManager.default.removeItem(at: icon)
        try FileManager.default.copyItem(at: source, to: icon)
        try String(contentsOf: source.appending(path: "icon.json"), encoding: .utf8)
            .replacing(spelled(OhmIconBackground.ember.color), with: spelled(background.color))
            .replacing(spelled(OhmIconBackground.ember.tab), with: spelled(background.tab))
            .write(to: icon.appending(path: "icon.json"), atomically: true, encoding: .utf8)
    }

    // MARK: - Actions - Drawings

    /// One drawing for every color. In each of the system's pictures of the
    /// icon, a pixel is very nearly some light of its own plus a share of the
    /// color, so the light goes in the red channel and half the share, which can
    /// pass one, in the green, each the least-squares fit over the shipped backgrounds.
    static func drawing(_ rendition: String) throws -> CGImage {
        let colors = OhmIconBackground.all.map { rendition == "Dark" ? $0.tab : $0.color }
        let mean = colors.reduce(0) { $0 + $1.sum() } / Double(colors.count * 3)
        let spread = colors.reduce(0) { $0 + (($1 - mean) * ($1 - mean)).sum() }
        var light = [Double](repeating: 0, count: tile * tile)
        var share = light
        var shape: CGImage?
        for (background, color) in zip(OhmIconBackground.all, colors) {
            let file = FileManager.default.temporaryDirectory.appending(path: "ohm-icon.png")
            try export(background, rendition, side: tile, to: file)
            shape = NSBitmapImageRep(data: try Data(contentsOf: file))?.cgImage
            let picture = context(side: tile)
            picture.draw(shape!, in: CGRect(x: 0, y: 0, width: tile, height: tile))
            let bytes = picture.data!.assumingMemoryBound(to: UInt8.self)
            for pixel in light.indices {
                for channel in 0..<3 {
                    let value = Double(bytes[pixel * 4 + channel])
                    light[pixel] += value / Double(colors.count * 3)
                    share[pixel] += value * (color[channel] - mean) / spread
                }
            }
        }
        let result = context(side: canvas)
        let margin = (canvas - tile) / 2
        // The shadow the Dock and Finder draw under every icon.
        result.setShadow(offset: CGSize(width: 0, height: -8), blur: 31, color: CGColor(gray: 0, alpha: 0.25))
        result.draw(shape!, in: CGRect(x: margin, y: margin, width: tile, height: tile))
        let bytes = result.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<canvas {
            for x in 0..<canvas {
                let pixel = bytes + (y * canvas + x) * 4
                let (row, column) = (y - margin, x - margin)
                let isTile = (0..<tile).contains(row) && (0..<tile).contains(column)
                let own = isTile ? light[row * tile + column] - share[row * tile + column] * mean : 0
                let half = isTile ? share[row * tile + column] / 2 : 0
                pixel[0] = UInt8(min(max(own, 0), Double(pixel[3])))
                pixel[1] = UInt8(min(max(half, 0), Double(pixel[3])))
                pixel[2] = 0
            }
        }
        return result.makeImage()!
    }

    static func context(side: Int) -> CGContext {
        CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    // MARK: - Actions - Files

    static func write(_ image: CGImage, to file: URL) throws {
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: file)
    }

    /// Icon Composer's picture of the icon, in sRGB.
    static func export(_ background: OhmIconBackground, _ rendition: String, side: Int, to file: URL) throws {
        let script = #"""
            "$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool" "$1" --export-image \
                --output-file "$2" --platform macOS --rendition "$3" --width "$4" --height "$4" --scale 1 &&
                sips -m "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$2"
            """#
        let icon = icons.appending(path: "\(background.name).icon")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script, "sh", icon.path, file.path, rendition, "\(side)"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    }
}
