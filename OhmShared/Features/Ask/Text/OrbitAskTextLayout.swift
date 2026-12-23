import SwiftUI

#if os(macOS)
    import AppKit
    typealias OrbitPlatformColor = NSColor
    typealias OrbitPlatformFont = NSFont
#else
    import UIKit
    typealias OrbitPlatformColor = UIColor
    typealias OrbitPlatformFont = UIFont
#endif

extension NSAttributedString.Key {
    /// An `OrbitAskLineMark` drawn on every line of its paragraph.
    static let orbitLine = NSAttributedString.Key("ohm.ask.line")
    /// A ground with round corners behind inline code, given as its color.
    static let orbitChip = NSAttributedString.Key("ohm.ask.chip")
    /// What a list marker, an equation or a picture is copied as.
    static let orbitSource = NSAttributedString.Key("ohm.ask.source")
}

/// What lies behind and beside a line: a diff's color, a line's numbers, a quote's bar.
final class OrbitAskLineMark: NSObject {
    // MARK: - Variables

    let ground: OrbitPlatformColor?
    /// The numbers before the line, and where the space for them ends.
    let number: String?
    let numberEnd: CGFloat
    let bar: OrbitPlatformColor?

    // MARK: - Initializers

    init(
        ground: OrbitPlatformColor? = nil, number: String? = nil, numberEnd: CGFloat = 0, bar: OrbitPlatformColor? = nil
    ) {
        self.ground = ground
        self.number = number
        self.numberEnd = numberEnd
        self.bar = bar
    }
}

/// Lays out Ask's text, on the Mac and on iPhone and iPad, and draws what lies behind it. Only the lines on screen are
/// drawn, so a long output costs what its visible part does.
final class OrbitAskTextLayout: NSLayoutManager {
    // MARK: - Variables

    /// How wide a line's ground is, which a line that scrolls sideways is wider than.
    var lineWidth: CGFloat = 0
    /// The places Find in Chat marks, and the one it is at.
    var found: [NSRange] = []
    var current: NSRange?

    // MARK: - Actions

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        guard let storage = textStorage, storage.length > 0 else { return }
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, glyphs, _ in
            let start = self.characterIndexForGlyph(at: glyphs.location)
            guard start < storage.length,
                let mark = storage.attribute(.orbitLine, at: start, effectiveRange: nil) as? OrbitAskLineMark
            else { return }
            let line = CGRect(
                x: origin.x, y: rect.minY + origin.y, width: max(self.lineWidth, rect.width), height: rect.height)
            if let ground = mark.ground {
                ground.setFill()
                Self.fill(line)
            }
            if let bar = mark.bar {
                bar.setFill()
                Self.fill(CGRect(x: origin.x, y: line.minY, width: 2, height: line.height))
            }
            // A wrapped line says its number once.
            if let number = mark.number, start == 0 || (storage.string as NSString).character(at: start - 1) == 0x0A {
                let baseline = line.minY + self.location(forGlyphAt: glyphs.location).y
                self.draw(number, endingAt: origin.x + mark.numberEnd, on: baseline, like: start, of: storage)
            }
        }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.orbitChip, in: characters) { color, range, _ in
            guard let color = color as? OrbitPlatformColor else { return }
            self.fill(range, with: color, at: origin, in: storage)
        }
        for place in found where NSIntersectionRange(place, characters).length > 0 {
            let color = OrbitPlatformColor.systemYellow.withAlphaComponent(place == current ? 0.85 : 0.35)
            fill(place, with: color, at: origin, in: storage)
        }
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
        guard let storage = textStorage, let container = textContainers.first else { return }
        #if os(macOS)
            let context = NSGraphicsContext.current?.cgContext
        #else
            let context = UIGraphicsGetCurrentContext()
        #endif
        guard let context else { return }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.attachment, in: characters) { formula, range, _ in
            guard let shapes = (formula as? BrowserAskFormulaAttachment)?.shapes else { return }
            let glyph = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let size = self.attachmentSize(forGlyphAt: glyph.location)
            let line = self.lineFragmentRect(forGlyphAt: glyph.location, effectiveRange: nil)
            let place = self.location(forGlyphAt: glyph.location)
            let left = self.boundingRect(forGlyphRange: glyph, in: container).minX
            // The place is the formula's lower left corner, and its shapes count up from there.
            context.saveGState()
            context.translateBy(x: origin.x + left, y: origin.y + line.minY + place.y)
            context.scaleBy(x: 1, y: -1)
            context.clip(to: CGRect(origin: .zero, size: size).insetBy(dx: -2, dy: -2))
            context.drawPDFPage(shapes)
            context.restoreGState()
        }
    }

    /// Lays a ground with round corners behind the letters in `range`.
    private func fill(_ range: NSRange, with color: OrbitPlatformColor, at origin: CGPoint, in text: NSTextStorage) {
        guard let container = textContainers.first else { return }
        let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? OrbitPlatformFont
        color.setFill()
        enumerateEnclosingRects(
            forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil),
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
        ) { rect, _ in
            // The line is as tall as its spacing, and the ground only as its letters.
            let tall = min(rect.height, (font.map { $0.ascender - $0.descender } ?? rect.height) + 3)
            Self.fill(
                CGRect(x: rect.minX + origin.x - 2, y: rect.minY + origin.y, width: rect.width + 4, height: tall),
                radius: 4)
        }
    }

    private func draw(
        _ number: String, endingAt end: CGFloat, on baseline: CGFloat, like index: Int, of text: NSTextStorage
    ) {
        let font =
            text.attribute(.font, at: index, effectiveRange: nil) as? OrbitPlatformFont
            ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        let lift = text.attribute(.baselineOffset, at: index, effectiveRange: nil) as? CGFloat ?? 0
        let string = NSAttributedString(
            string: number,
            attributes: [
                .font: font,
                .foregroundColor: OrbitPlatformColor.orbitTertiary,
            ])
        string.draw(at: CGPoint(x: end - string.size().width, y: baseline - lift - font.ascender))
    }

    private static func fill(_ rect: CGRect, radius: CGFloat = 0) {
        #if os(macOS)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        #else
            UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
        #endif
    }
}

extension OrbitPlatformColor {
    #if os(macOS)
        static var orbitPrimary: NSColor { .labelColor }
        static var orbitSecondary: NSColor { .secondaryLabelColor }
        static var orbitTertiary: NSColor { .tertiaryLabelColor }
        static var orbitAccent: NSColor { .controlAccentColor }
    #else
        static var orbitPrimary: UIColor { .label }
        static var orbitSecondary: UIColor { .secondaryLabel }
        static var orbitTertiary: UIColor { .tertiaryLabel }
        static var orbitAccent: UIColor { .tintColor }
    #endif

    /// One color for the light and one for the dark, each `0xrrggbb`.
    static func orbit(light: Int, dark: Int, alpha: CGFloat = 1) -> OrbitPlatformColor {
        func color(_ hex: Int) -> OrbitPlatformColor {
            OrbitPlatformColor(
                red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255,
                alpha: alpha)
        }
        let (day, night) = (color(light), color(dark))
        #if os(macOS)
            return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day }
        #else
            return UIColor { $0.userInterfaceStyle == .dark ? night : day }
        #endif
    }
}
