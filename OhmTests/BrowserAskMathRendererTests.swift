import XCTest

@testable import Ohm

final class BrowserAskMathRendererTests: XCTestCase {
    func testSplitsGaussSeidelMultiEquationBlock() {
        let input = #"""
        M = \begin{pmatrix} 1 & 0 \\ -c & 1 \end{pmatrix},\quad K = \begin{pmatrix} 0 & c \\ 0 & 0 \end{pmatrix},\quad M^{-1} = \begin{pmatrix} 1 & 0 \\ c & 1 \end{pmatrix},\; R = M^{-1}K = \begin{pmatrix} 0 & c \\ 0 & c^2 \end{pmatrix}
        """#
        let parts = BrowserAskDisplayMathBlock.splitTopLevelQuadSeparators(input)
        XCTAssertEqual(parts.count, 4)
        XCTAssertTrue(parts[0].hasPrefix("M = \\begin{pmatrix}"))
        XCTAssertTrue(parts[1].hasPrefix("K = \\begin{pmatrix}"))
        XCTAssertTrue(parts[2].hasPrefix("M^{-1} = \\begin{pmatrix}"))
        XCTAssertTrue(parts[3].hasPrefix("R = M^{-1}K = \\begin{pmatrix}"))
    }

    func testDoesNotSplitInsideNestedPmatrix() {
        let input = #"""
        B = \begin{pmatrix} \begin{pmatrix} 1, 0 \end{pmatrix} & a = 1,\quad b = 2 \\ 0 & 1 \end{pmatrix}
        """#
        let parts = BrowserAskDisplayMathBlock.splitTopLevelQuadSeparators(input)
        XCTAssertEqual(parts, [input])
    }

    func testBareQuadPreservesTextConditionsButSplitsEquations() {
        let condition = #"f(x) = 0 \quad \text{if } x < 0"#
        XCTAssertEqual(BrowserAskDisplayMathBlock.splitTopLevelQuadSeparators(condition), [condition])

        let twoEquations = #"a = 1 \quad b = 2"#
        XCTAssertEqual(BrowserAskDisplayMathBlock.splitTopLevelQuadSeparators(twoEquations), ["a = 1", "b = 2"])
    }

    func testPreservesIntervalNotationAndParenthesizedCommas() {
        let interval = #"x \in [0, 1) \text{ and } y \in (a, b]"#
        XCTAssertEqual(BrowserAskDisplayMathBlock.splitTopLevelQuadSeparators(interval), [interval])

        let equationWithInterval = #"f(x) = 1 \text{ on } [0, 1), g(x) = 2"#
        let parts = BrowserAskDisplayMathBlock.splitTopLevelQuadSeparators(equationWithInterval)
        XCTAssertEqual(parts, [#"f(x) = 1 \text{ on } [0, 1)"#, #"g(x) = 2"#])
    }

    func testWrapsMatrixCellLeadingUnaryMinusWithoutTouchingBinaryMinus() {
        let raw = #"\begin{pmatrix} 1 & -c \\ -c & 1 - c \end{pmatrix}"#
        let normalized = BrowserAskDisplayMathBlock.normalize(raw)
        XCTAssertEqual(normalized, #"\begin{pmatrix} 1 & {-}c \\ {-}c & 1 - c \end{pmatrix}"#)
        // Idempotent on second pass.
        XCTAssertEqual(BrowserAskDisplayMathBlock.normalize(normalized), normalized)

        let arrayRaw = #"\begin{array}{cc} -1 & a - b \\ -c & -2 \end{array}"#
        XCTAssertEqual(
            BrowserAskDisplayMathBlock.normalize(arrayRaw),
            #"\begin{array}{cc} {-}1 & a - b \\ {-}c & {-}2 \end{array}"#
        )
    }
}
