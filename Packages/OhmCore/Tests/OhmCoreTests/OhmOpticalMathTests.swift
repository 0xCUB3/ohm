import CoreGraphics
import Testing
@testable import OhmCore

@Suite("OhmOpticalMath")
struct OhmOpticalMathTests {
    @Test("3-step nested corner radius matches concentric, border, floor, and ease-back regimes")
    func nestedRadiusRegimes() {
        // Step 1: R=12, p=4, b=0 -> 8
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 4, border: 0) == 8)
        // Step 2: R=12, p=4, b=1 -> 7 (border counts toward edge distance)
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 4, border: 1) == 7)
        // Step 3a: Floor at R/2 = 6 for d in [6, 12]
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 5, border: 1) == 6)
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 8, border: 1) == 6)
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 11, border: 1) == 6)
        // Step 3b: Ease back from 6 to own (12) between d=12 and d=24
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 15, border: 1) == 8)
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 17, border: 1) == 9)
        // Fully back to own radius at d >= 2R
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 23, border: 1) == 12)
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 40, border: 1) == 12)
        // Custom own radius different from outer
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 17, border: 1, own: 10) == 8)
        #expect(OhmOpticalMath.nestedRadius(outer: 12, padding: 30, border: 1, own: 10) == 10)
    }

    @Test("Optical icon-button horizontal padding gives the text side +2 pt over the icon side")
    func opticalButtonPadding() {
        let none = OhmOpticalMath.opticalHorizontalPadding(base: 14, iconEdge: .none)
        #expect(none.leading == 14 && none.trailing == 14)

        let leadingIcon = OhmOpticalMath.opticalHorizontalPadding(base: 14, iconEdge: .leading)
        #expect(leadingIcon.trailing - leadingIcon.leading == 2)

        let trailingIcon = OhmOpticalMath.opticalHorizontalPadding(base: 14, iconEdge: .trailing)
        #expect(trailingIcon.leading - trailingIcon.trailing == 2)
    }

    @Test("Optical vertical card padding trims ascender air above caps and descender air below baseline")
    func opticalVerticalTrim() {
        // Typical 16pt SF Pro: ascender ~15.2, capHeight ~11.3 (topAir 3.9), descender ~-3.8 (bottomAir 3.8)
        let insets = OhmOpticalMath.opticalVerticalPadding(
            base: 24,
            topAscender: 15.2,
            topCapHeight: 11.3,
            bottomDescender: -3.8
        )
        #expect(insets.top == 20.0)
        #expect(insets.bottom == 20.0)
    }

    @Test("Pill button π compensation gives concentric icon end and expanded text end")
    func pillPiCompensation() {
        // Full pill: py=8, px=16, r=pill=18.6 -> piCompensation ≈ 3.99 -> textEnd=20, iconEnd=8
        let leading = OhmOpticalMath.pillHorizontalPadding(py: 8, px: 16, radius: 18.6, pillRadius: 18.6, iconEdge: .leading)
        #expect(leading.leading == 14 || leading.leading == 8) // iconEnd uses concentric min(px, max(py, px-2)) or py
        #expect(leading.trailing == 20.0)

        let textOnly = OhmOpticalMath.pillHorizontalPadding(py: 8, px: 16, radius: 18.6, pillRadius: 18.6, iconEdge: .none)
        #expect(textOnly.leading == 20.0)
        #expect(textOnly.trailing == 20.0)

        // Sharp button (r=0): zero π compensation
        let sharp = OhmOpticalMath.pillHorizontalPadding(py: 8, px: 16, radius: 0, pillRadius: 18.6, iconEdge: .none)
        #expect(sharp.leading == 16.0 && sharp.trailing == 16.0)
    }

    @Test("Optical symbol center-of-mass offsets nudge asymmetric glyphs")
    func symbolOffsets() {
        #expect(OhmOpticalMath.symbolOpticalOffset(for: "play.fill").x > 0)
        #expect(OhmOpticalMath.symbolOpticalOffset(for: "square.and.pencil") == CGPoint(x: 0.5, y: -0.5))
        #expect(OhmOpticalMath.symbolOpticalOffset(for: "plus") == .zero)
    }
}
