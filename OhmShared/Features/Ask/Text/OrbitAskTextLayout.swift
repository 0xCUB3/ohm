import OhmCore
import SwiftUI

extension NSAttributedString.Key {
    /// An `OrbitAskLineMark` drawn on every line of its paragraph.
    static let orbitLine = NSAttributedString.Key("ohm.ask.line")
    /// A ground with round corners behind inline code, given as its color.
    static let orbitChip = NSAttributedString.Key("ohm.ask.chip")
    /// The host of the site whose icon is drawn there.
    static let orbitSite = NSAttributedString.Key("ohm.ask.site")
    /// An `OrbitAskFileMark` carried by every character of an inline file reference.
    static let orbitFile = NSAttributedString.Key("ohm.ask.file")
    /// An `OrbitAskFileMark` whose real icon is drawn in this kerned placeholder.
    static let orbitFileIcon = NSAttributedString.Key("ohm.ask.fileIcon")
    /// What a list marker, an equation or a picture is copied as.
    static let orbitSource = NSAttributedString.Key("ohm.ask.source")
}

/// Describes an inline file reference rendered in Ask prose with its real icon and quiet line suffix.
final class OrbitAskFileMark: NSObject, @unchecked Sendable {
    // MARK: - Variables

    let link: ChatFileLink
    let resolvedPath: String?
    let isRemote: Bool
    let displayName: String

    var fileURL: URL? {
        guard !isRemote, let resolvedPath else { return nil }
        return URL(filePath: resolvedPath).standardizedFileURL
    }

    var tooltip: String {
        let base = resolvedPath ?? link.path
        let suffix = link.lineSuffix ?? ""
        return base + suffix
    }

    var spokenLabel: String {
        var parts = [String(localized: "File"), displayName]
        if let range = link.lineRange {
            if range.lowerBound == range.upperBound {
                parts.append(String(localized: "line \(range.lowerBound)"))
            } else {
                parts.append(String(localized: "lines \(range.lowerBound) to \(range.upperBound)"))
            }
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - Initializers

    init(link: ChatFileLink, resolvedPath: String?, isRemote: Bool, displayName: String) {
        self.link = link
        self.resolvedPath = resolvedPath
        self.isRemote = isRemote
        self.displayName = displayName
    }

    // MARK: - Actions

    static func iconText(
        _ mark: OrbitAskFileMark, size: CGFloat, like look: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        let font = look[.font] as? OrbitPlatformFont ?? .systemFont(ofSize: size)
        return NSAttributedString(
            string: OrbitAskSiteMark.letter,
            attributes: look.merging([
                .orbitFile: mark, .orbitFileIcon: mark, .orbitSource: "",
                .kern: OrbitAskSiteMark.side(in: font) + (size * 0.25).rounded(),
            ]) { $1 })
    }

    @MainActor
    func draw(in box: CGRect) {
        #if os(macOS)
            let image = OrbitAskEditorStore.shared.icon(forFileAt: resolvedPath ?? link.filename, size: box.width)
            image.draw(
                in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high.rawValue])
        #else
            let symbol = OrbitAskFileRow.symbol(for: link)
            let color: UIColor = link.opensInBrowserTab ? .tintColor : .secondaryLabel
            if let image = UIImage(systemName: symbol)?.withTintColor(color, renderingMode: .alwaysOriginal) {
                image.draw(in: box)
            }
        #endif
    }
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

/// The room a site's icon takes before a link's words: one letter of no width that a line never breaks after, widened.
/// The icon is drawn there, so it neither makes the line taller nor moves a word when it comes later.
enum OrbitAskSiteMark {
    static let letter = "\u{2060}"

    /// A little taller than a capital letter, and centered on it: smaller, nobody would know the icon.
    static func side(in font: OrbitPlatformFont) -> CGFloat { (font.capHeight * 1.35).rounded() }

    static func text(_ site: String, size: CGFloat, like look: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let font = look[.font] as? OrbitPlatformFont ?? .systemFont(ofSize: size)
        return NSAttributedString(
            string: letter,
            attributes: look.merging([
                .orbitSite: site, .orbitSource: "", .kern: side(in: font) + (size * 0.25).rounded(),
            ]) { $1 })
    }

    @MainActor
    static func draw(
        _ icon: FaviconAssets.Image?, in box: CGRect, isDark: Bool, onReady: @escaping @MainActor () -> Void
    ) {
        guard let icon,
            let image = OrbitFaviconCache.shared.image(for: icon, targetPoints: box.width, onReady: onReady)
        else { return }
        #if os(macOS)
            let context = NSGraphicsContext.current?.cgContext
        #else
            let context = UIGraphicsGetCurrentContext()
        #endif
        context?.saveGState()
        context?.addPath(CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil))
        context?.clip()
        if isDark, OrbitFaviconCache.shared.isDarkMark(icon) {
            context?.setFillColor(CGColor(gray: 1, alpha: 1))
            context?.fill(box)
        }
        #if os(macOS)
            image.draw(
                in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high.rawValue])
        #else
            image.draw(in: box)
        #endif
        context?.restoreGState()
    }
}

/// Keeps the place of something that isn't text, so a selection runs over it and takes its source along.
enum OrbitAskStandIn {
    #if os(macOS)
        @MainActor private static let blank = NSImage(size: CGSize(width: 1, height: 1))
    #else
        @MainActor private static let blank = UIImage()
    #endif

    @MainActor
    static func text(_ source: String, size: CGSize) -> NSAttributedString {
        let attachment = NSTextAttachment(data: nil, ofType: nil)
        attachment.image = blank
        attachment.bounds = CGRect(origin: .zero, size: CGSize(width: size.width, height: max(1, size.height - 4)))
        let text = NSMutableAttributedString(attachment: attachment)
        text.addAttributes(
            [.orbitSource: source, .font: OrbitPlatformFont.systemFont(ofSize: 1)],
            range: NSRange(location: 0, length: text.length))
        return text
    }
}

/// Lays out Ask's text, on the Mac and on iPhone and iPad, and draws what lies behind it. Only the lines on screen are
/// drawn, so a long output costs what its visible part does.
final class OrbitAskTextLayout: NSLayoutManager {
    // MARK: - Static Variables

    /// The alpha used for a newly revealed trailing chunk before it eases to full opacity.
    private static let entryAlpha: CGFloat = 0.52

    // MARK: - Variables

    /// How wide a line's ground is, which a line that scrolls sideways is wider than.
    var lineWidth: CGFloat = 0
    /// The places Find in Chat marks, and the one it is at.
    var found: [NSRange] = []
    var current: NSRange?
    /// The icons of the sites it links to, by host, and nil for one that has none. One not looked up yet isn't there.
    @MainActor var icons: [String: FaviconAssets.Image?] = [:] {
        didSet {
            guard icons != oldValue else { return }
            drawIcon = { [weak self] site, box in
                guard let self, let icon = icons[site] ?? nil else { return }
                OrbitAskSiteMark.draw(icon, in: box, isDark: isDark) { [weak self] in
                    self?.changed()
                }
            }
            changed()
        }
    }
    private var drawIcon: (@MainActor (String, CGRect) -> Void)?
    var isDark = false {
        didSet { if isDark != oldValue { changed() } }
    }
    /// The part of a selection that began in another text.
    var selected: NSRange? {
        didSet { if selected != oldValue { changed() } }
    }
    /// Ordered, non-overlapping newly revealed chunks easing to full opacity on the display clock.
    private var coming: [(range: NSRange, start: CFTimeInterval)] = []
    var isInFront = true {
        didSet { if isInFront != oldValue, selected != nil { changed() } }
    }
    /// The words a quote is of, and how strongly they are marked.
    var quoted: (range: NSRange, strength: CGFloat)? {
        didSet { changed() }
    }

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
        let now = CACurrentMediaTime()
        storage.enumerateAttribute(.orbitChip, in: characters) { color, range, _ in
            guard let color = color as? OrbitPlatformColor else { return }
            let alpha = self.alpha(intersecting: range, at: now)
            self.fill(
                range, with: alpha < 1 ? color.withAlphaComponent(color.cgColor.alpha * alpha) : color,
                at: origin,
                in: storage,
                trimsTrailingWhitespace: true)
        }
        for place in found where NSIntersectionRange(place, characters).length > 0 {
            let color = OrbitPlatformColor.systemYellow.withAlphaComponent(place == current ? 0.85 : 0.35)
            fill(place, with: color, at: origin, in: storage)
        }
        if let selected, NSMaxRange(selected) <= storage.length {
            // Grayed with the text it began in, while the window is behind another.
            (isInFront ? OrbitPlatformColor.orbitSelection : .orbitQuietSelection).setFill()
            enumerateEnclosingRects(
                forGlyphRange: glyphRange(forCharacterRange: selected, actualCharacterRange: nil),
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainers[0]
            ) { rect, _ in Self.fill(rect.offsetBy(dx: origin.x, dy: origin.y)) }
        }
        if let quoted, NSMaxRange(quoted.range) <= storage.length {
            let color = OrbitPlatformColor.orbitAccent.withAlphaComponent(0.3 * quoted.strength)
            fill(quoted.range, with: color, at: origin, in: storage)
        }
    }

    private func changed() {
        guard let storage = textStorage else { return }
        invalidateDisplay(forCharacterRange: NSRange(location: 0, length: storage.length))
    }

    private static func alpha(at time: CFTimeInterval, since start: CFTimeInterval) -> CGFloat {
        let left = min(max(1 - (time - start) / OrbitAskPace.fade, 0), 1)
        return entryAlpha + (1 - entryAlpha) * (1 - left * left * left)
    }

    private func alpha(intersecting range: NSRange, at time: CFTimeInterval) -> CGFloat {
        coming.first { NSIntersectionRange($0.range, range).length > 0 }
            .map { Self.alpha(at: time, since: $0.start) } ?? 1
    }

    /// Marks `range` to ease smoothly from `entryAlpha` to full opacity on the display clock.
    func comeIn(_ range: NSRange) {
        guard range.length > 0 else { return }
        let length = textStorage?.length ?? 0
        coming.removeAll { entry in
            guard NSMaxRange(entry.range) > range.location else { return false }
            if NSMaxRange(entry.range) <= length { invalidateDisplay(forCharacterRange: entry.range) }
            return true
        }
        coming.append((range, CACurrentMediaTime()))
    }

    /// Advances fading chunks along the `0.14 s` ease-out ramp on the shared display clock.
    func fadeOn(to time: CFTimeInterval) -> Bool {
        guard !coming.isEmpty else { return false }
        let length = textStorage?.length ?? 0
        coming = coming.compactMap { entry in
            guard NSMaxRange(entry.range) <= length else { return nil }
            invalidateDisplay(forCharacterRange: entry.range)
            return time - entry.start < OrbitAskPace.fade ? entry : nil
        }
        return !coming.isEmpty
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        #if os(macOS)
            let context = NSGraphicsContext.current?.cgContext
        #else
            let context = UIGraphicsGetCurrentContext()
        #endif
        guard let context else { return }
        guard !coming.isEmpty, let length = textStorage?.length else {
            return draw(glyphs, at: origin, in: context)
        }
        let now = CACurrentMediaTime()
        var cursor = glyphs.location
        let end = NSMaxRange(glyphs)
        for entry in coming where NSMaxRange(entry.range) <= length {
            let part = NSIntersectionRange(
                glyphRange(forCharacterRange: entry.range, actualCharacterRange: nil),
                NSRange(location: cursor, length: end - cursor))
            guard part.length > 0 else { continue }
            draw(NSRange(location: cursor, length: part.location - cursor), at: origin, in: context)
            context.saveGState()
            context.setAlpha(Self.alpha(at: now, since: entry.start))
            draw(part, at: origin, in: context)
            context.restoreGState()
            cursor = NSMaxRange(part)
            if cursor >= end { return }
        }
        draw(NSRange(location: cursor, length: end - cursor), at: origin, in: context)
    }

    private func draw(_ glyphs: NSRange, at origin: CGPoint, in context: CGContext) {
        guard glyphs.length > 0, let storage = textStorage, let container = textContainers.first else { return }
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.orbitSite, in: characters) { site, range, _ in
            guard let site = site as? String, let drawIcon = self.drawIcon,
                let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? OrbitPlatformFont
            else { return }
            let glyph = self.glyphIndexForCharacter(at: range.location)
            let line = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let place = self.location(forGlyphAt: glyph)
            let side = OrbitAskSiteMark.side(in: font)
            let box = CGRect(
                x: origin.x + line.minX + place.x,
                y: origin.y + line.minY + place.y - (font.capHeight + side) / 2, width: side, height: side)
            // Text is only ever drawn there.
            MainActor.assumeIsolated { drawIcon(site, box) }
        }
        storage.enumerateAttribute(.orbitFileIcon, in: characters) { value, range, _ in
            guard let mark = value as? OrbitAskFileMark,
                let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? OrbitPlatformFont
            else { return }
            let glyph = self.glyphIndexForCharacter(at: range.location)
            let line = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let place = self.location(forGlyphAt: glyph)
            let side = OrbitAskSiteMark.side(in: font)
            let box = CGRect(
                x: origin.x + line.minX + place.x,
                y: origin.y + line.minY + place.y - (font.capHeight + side) / 2, width: side, height: side)
            MainActor.assumeIsolated { mark.draw(in: box) }
        }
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
    private func fill(
        _ range: NSRange, with color: OrbitPlatformColor, at origin: CGPoint, in text: NSTextStorage,
        trimsTrailingWhitespace: Bool = false
    ) {
        guard let container = textContainers.first else { return }
        let fullGlyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard fullGlyphs.length > 0 else { return }
        let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? OrbitPlatformFont
        let isText = text.attribute(.attachment, at: range.location, effectiveRange: nil) == nil
        let backing = text.string as NSString
        color.setFill()
        enumerateLineFragments(forGlyphRange: fullGlyphs) { _, usedRect, _, lineGlyphs, _ in
            var visible = NSIntersectionRange(fullGlyphs, lineGlyphs)
            if trimsTrailingWhitespace {
                // Trim trailing wrap whitespace so wrapped inline code pills never bleed to the margin.
                while visible.length > 0 {
                    let charIndex = self.characterIndexForGlyph(at: NSMaxRange(visible) - 1)
                    if charIndex < backing.length,
                        let scalar = UnicodeScalar(backing.character(at: charIndex)),
                        CharacterSet.whitespacesAndNewlines.contains(scalar)
                    {
                        visible.length -= 1
                    } else {
                        break
                    }
                }
            }
            guard visible.length > 0 else { return }
            let clipped = self.boundingRect(forGlyphRange: visible, in: container).intersection(usedRect)
            guard !clipped.isNull, clipped.width > 0.5 else { return }
            // The line is as tall as its spacing, and the ground only as its letters.
            let tall = min(
                clipped.height,
                isText ? (font.map { $0.ascender - $0.descender } ?? clipped.height) + 3 : clipped.height)
            Self.fill(
                CGRect(
                    x: clipped.minX + origin.x - 2, y: clipped.minY + origin.y,
                    width: clipped.width + 4, height: tall),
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
        static var orbitSelection: NSColor { .selectedTextBackgroundColor }
        static var orbitQuietSelection: NSColor { .unemphasizedSelectedTextBackgroundColor }
    #else
        static var orbitPrimary: UIColor { .label }
        static var orbitSecondary: UIColor { .secondaryLabel }
        static var orbitTertiary: UIColor { .tertiaryLabel }
        static var orbitAccent: UIColor { .tintColor }
        static var orbitSelection: UIColor { .tintColor.withAlphaComponent(0.2) }
        static var orbitQuietSelection: UIColor { orbitSelection }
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
