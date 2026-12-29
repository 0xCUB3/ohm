@_spi(Textual) import SwiftUIMath
import XCTest

@testable import Ohm

final class BrowserAskMathRendererTests: XCTestCase {
    func testFootnotesShowTheirNumbersAndCodeKeepsItsOwn() {
        func shown(_ text: String) -> String { String(BrowserAskRichParagraph.inlineMarkdown(text).characters) }
        XCTAssertEqual(shown("It holds[^1]: see below[^12]."), "It holds¹: see below¹².")
        XCTAssertEqual(shown("[^1]: The *first* source\n[^2]: Another"), "¹ The first source\n² Another")
        XCTAssertEqual(shown("Use `[^1]` to leave out a 1"), "Use [^1] to leave out a 1")
    }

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

    func testParsesMarkdownPipeTablesAndMathIntoNativeBlocks() {
        let markdown = """
            ### Theorem ($O(n \\log n)$)

            Check #hashtag stays a paragraph, and $$a^2 + b^2 = c^2$$ splits cleanly.

            ---

            | Name | Score | Trend |
            | :--- | :---: | ---: |
            | Alpha | $x^2$ | 42 |
            | Beta \\| 2 | $y$ | 7 |

            \\begin{align*}
            f(x) &= x^2 + 1 \\\\
            g(x) &= \\frac{1}{x}
            \\end{align*}
            """
        let blocks = BrowserAskMathParser.blocks(in: markdown)
        XCTAssertEqual(
            blocks,
            [
                .heading(level: 3, text: "Theorem ($O(n \\log n)$)"),
                .paragraph("Check #hashtag stays a paragraph, and"),
                .displayMath("a^2 + b^2 = c^2"),
                .paragraph("splits cleanly."),
                .divider,
                .table(
                    headers: ["Name", "Score", "Trend"],
                    alignments: [.leading, .center, .trailing],
                    rows: [
                        ["Alpha", "$x^2$", "42"],
                        ["Beta | 2", "$y$", "7"],
                    ]
                ),
                .displayMath(
                    """
                    \\begin{align*}
                    f(x) &= x^2 + 1 \\\\
                    g(x) &= \\frac{1}{x}
                    \\end{align*}
                    """),
            ]
        )
    }

    @MainActor
    func testNativeSwiftUIMathRendersCommonLaTeXConstructs() {
        let font = Math.Font(name: .latinModern, size: 15)
        let samples: [String] = [
            #"E = mc^2"#,
            #"\frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#,
            #"\sum_{i=1}^{n} i = \frac{n(n+1)}{2}"#,
            #"\int_{0}^{\infty} e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#,
            #"\begin{align*} f(x) &= x^2 + 1 \\ g(x) &= \operatorname{arg\,max}_t \boldsymbol{v}^\top t \end{align*}"#,
            #"\begin{equation} \mathbb{E}[X] = \int x\,p(x)\,dx \end{equation}"#,
            #"\begin{gather*} a = 1 \\ b = 2 \end{gather*}"#,
            #"\begin{dcases} x^2 & x \ge 0 \\ -x & x < 0 \end{dcases}"#,
            #"\begin{array}{cc} -1 & a - b \\ -c & -2 \end{array}"#,
            #"\boxed{\nabla \cdot \mathbf{E} = \frac{\rho}{\varepsilon_0}} \tag{1}"#,
            #"D \cap E \cap F = \varnothing."#,
            #"x \coloneqq \bigl(\bigcup_{i=1}^n A_i\bigr) \setminus \varnothing"#,
            #"a \equiv b \bmod m \iff m \mid (a - b)"#,
            #"\therefore x \leqslant y \dotsc z \text{ and } \underbrace{a + b}_{c} \triangleq k \checkmark"#,
            #"f \colon X \longmapsto Y \text{ with } A \nsubseteq B \text{ and } p \nmid q"#,
        ]

        for sample in samples {
            let dec = BrowserAskDisplayMathBlock.extractDisplayDecorations(sample)
            let lines = BrowserAskDisplayMathBlock.renderableLines(from: dec.body, font: font, maxWidth: 480)
            XCTAssertFalse(lines.isEmpty, "Failed to typeset LaTeX natively: \(sample)")
        }
        XCTAssertTrue(
            BrowserAskDisplayMathBlock.prepareForSwiftUIMath(#"\bigcup_{i=1}^n A_i"#).contains(#"\bigcup"#),
            "Whole-command replacement must not corrupt \\bigcup"
        )
    }

    func testParsesLeadingDisplayMathWithTrailingTextAndPreservesCurrencyAndTablePipes() {
        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: "$$E = mc^2$$ where $E$ is energy."),
            [
                .displayMath("E = mc^2"),
                .paragraph("where $E$ is energy."),
            ]
        )

        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: #"\[x + 1\] and more"#),
            [
                .displayMath("x + 1"),
                .paragraph("and more"),
            ]
        )

        let currencySegments = BrowserAskMathParser.inlineSegments(in: "costs $5-$10 and $100k–$200k")
        XCTAssertFalse(
            currencySegments.contains { segment in
                if case .math = segment { return true }
                return false
            }
        )

        let pipeTable = """
            | Label | Vector | Scalar |
            | --- | --- | --- |
            | Norm | $\\|v\\|$ | $|x|$ |
            """
        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: pipeTable),
            [
                .table(
                    headers: ["Label", "Vector", "Scalar"],
                    alignments: [.leading, .leading, .leading],
                    rows: [["Norm", "$\\|v\\|$", "$|x|$"]]
                )
            ]
        )
    }

    func testInlineMathPreservesBoldAndLinkMarkdownAcrossMathSpans() {
        let boldRuns = BrowserAskRichParagraph.inlineRuns(in: "**$x$ is prime**")
        var sawBoldMath = false
        var sawBoldText = false
        for run in boldRuns {
            switch run {
            case .math(let latex, _, _):
                XCTAssertEqual(latex, "x")
                sawBoldMath = true
            case .attributed(let attr):
                let text = String(attr.characters)
                XCTAssertFalse(text.contains("**"), "Unexpected literal ** in: \(text)")
                if text.contains("is prime") {
                    XCTAssertTrue(attr.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
                    sawBoldText = true
                }
            }
        }
        XCTAssertTrue(sawBoldMath)
        XCTAssertTrue(sawBoldText)

        let expectedURL = URL(string: "https://example.com")!
        let linkRuns = BrowserAskRichParagraph.inlineRuns(in: "[see $f(x)$](https://example.com)")
        var sawLinkedText = false
        var sawLinkedMath = false
        for run in linkRuns {
            switch run {
            case .attributed(let attr):
                if String(attr.characters).contains("see") {
                    XCTAssertEqual(attr.link, expectedURL)
                    sawLinkedText = true
                }
            case .math(let latex, let raw, let link):
                XCTAssertEqual(latex, "f(x)")
                XCTAssertEqual(link, expectedURL)
                let fallback = BrowserAskRichParagraph.linkedMathFallback(latex: latex, raw: raw, link: expectedURL)
                XCTAssertEqual(String(fallback.characters), "f(x)")
                XCTAssertEqual(fallback.link, expectedURL)
                sawLinkedMath = true
            }
        }
        XCTAssertTrue(sawLinkedText)
        XCTAssertTrue(sawLinkedMath)
    }

    func testBlockquoteSplittingAndBareQuoteMarker() {
        let markdown = """
            Intro paragraph
            > Quoted line 1
            > Quoted line 2
            Following paragraph
            """
        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: markdown),
            [
                .paragraph("Intro paragraph"),
                .paragraph("> Quoted line 1\n> Quoted line 2"),
                .paragraph("Following paragraph"),
            ]
        )

        let bare = ">\n> quoted"
        XCTAssertEqual(BrowserAskMathParser.blocks(in: bare), [.paragraph(">\n> quoted")])
        let firstLine =
            bare.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? ""
        XCTAssertTrue(BrowserAskMathParser.isQuoteLine(firstLine))
    }

    @MainActor
    func testAReplyReadsTheSameInPartsAsWholeAtEveryLength() {
        let reply = """
            Intro, then a list:

            1. One

               with more
            2. Two
               - nested

            After it.

            ```swift
            let a = 1

            let b = 2
            ```

            $$
            x = 1

            y = 2
            $$

            | A | B |
            |---|---|
            | 1 | 2 |

            <details><summary>Why</summary>

            Because.

            </details>

            > Quoted

            Done.
            """
        XCTAssertGreaterThan(OrbitAskMarkdown.parts(of: reply).count, 5)
        for length in 1...reply.count {
            let text = String(reply.prefix(length))
            XCTAssertEqual(OrbitAskMarkdown.parts(of: text).joined(), text)
            let blocks = OrbitAskMarkdown.pieces(of: text).flatMap { piece -> [BrowserAskMathParser.Block] in
                if case .blocks(let blocks) = piece { blocks } else { [] }
            }
            let whole = OrbitAskRichBlockParser.parse(text).flatMap { segment -> [BrowserAskMathParser.Block] in
                if case .markdown(let text) = segment { BrowserAskMathParser.blocks(in: text) } else { [] }
            }
            XCTAssertEqual(blocks, whole)
        }
    }

    func testListsKeepTheirMarkersNestingAndWrappedLines() {
        let markdown = """
            Here is why:
            - **First**: one
              goes on
            - Second
              - [x] Nested

            1. One

            2. Two
            Done in 2019. That was it.

            After
            """
        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: markdown),
            [
                .paragraph("Here is why:"),
                .list([
                    .init(marker: .bullet, depth: 0, text: "**First**: one\ngoes on"),
                    .init(marker: .bullet, depth: 0, text: "Second"),
                    .init(marker: .task(isDone: true), depth: 1, text: "Nested"),
                    .init(marker: .number("1."), depth: 0, text: "One", isLoose: true),
                    .init(marker: .number("2."), depth: 0, text: "Two\nDone in 2019. That was it.", isLoose: true),
                ]),
                .paragraph("After"),
            ])
        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: "It came out in\n2019. A good year."),
            [.paragraph("It came out in\n2019. A good year.")])
    }

    func testCombiningMarkAfterInlineMathKeepsMathRunAndDropsPlaceholder() {
        let runs = BrowserAskRichParagraph.inlineRuns(in: "a **$x$**\u{0301}b")
        var mathValues: [String] = []
        var textChunks: [String] = []
        for run in runs {
            switch run {
            case .math(let latex, _, _):
                mathValues.append(latex)
            case .attributed(let attr):
                let text = String(attr.characters)
                XCTAssertFalse(
                    text.unicodeScalars.contains { $0.value >= 0xE000 && $0.value <= 0xF8FF },
                    "Leaked PUA placeholder scalar into text run: \(text.debugDescription)"
                )
                textChunks.append(text)
            }
        }
        XCTAssertEqual(mathValues, ["x"])
        XCTAssertEqual(textChunks, ["a ", "\u{0301}b"])
    }

    func testLinkedMathFallbackPreservesDestinationURL() {
        let url = URL(string: "https://example.com/formula")!
        let runs = BrowserAskRichParagraph.inlineRuns(in: "[see $x^2$](https://example.com/formula)")
        guard
            case .math(let latex, let raw, let link)? = runs.first(where: {
                if case .math = $0 { true } else { false }
            })
        else {
            return XCTFail("Expected a .math run")
        }
        XCTAssertEqual(link, url)
        let fallback = BrowserAskRichParagraph.linkedMathFallback(latex: latex, raw: raw, link: url)
        XCTAssertEqual(String(fallback.characters), "x^2")
        XCTAssertEqual(fallback.link, url)
    }

    func testNestedAndTildeCodeFencesDoNotCloseEarlyOrParseMath() {
        let nested = [
            "````markdown",
            "```swift",
            "let note = \"keep literal\"",
            "```",
            "Formula stays code: $x^2$",
            "````",
            "Outside $z$",
        ].joined(separator: "\n")

        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: nested),
            [
                .code(
                    language: "markdown",
                    code: [
                        "```swift",
                        "let note = \"keep literal\"",
                        "```",
                        "Formula stays code: $x^2$",
                    ].joined(separator: "\n")
                ),
                .paragraph("Outside $z$"),
            ]
        )

        let tilde = [
            "~~~tex",
            "```",
            "$y^2$",
            "~~~",
        ].joined(separator: "\n")

        XCTAssertEqual(
            BrowserAskMathParser.blocks(in: tilde),
            [
                .code(language: "tex", code: "```\n$y^2$")
            ]
        )
    }

    /// The math library drops part of a formula it has to break, which a width rounded to the screen's pixels is enough
    /// for.
    func testAFormulaIsNeverBrokenByARoundedWidth() {
        for formula in [#"x = \frac{1}{2}"#, "O(n)", "a + b = c", "x^2"] {
            let whole = BrowserAskDisplayMathBlock.unbroken(#"\displaystyle "# + formula)
            for step in 0...20 {
                let font = Math.Font(name: .latinModern, size: 13 + CGFloat(step) * 0.15)
                func size(_ latex: String, fitting width: CGFloat?) -> CGSize {
                    Math.typographicBounds(
                        for: latex, fitting: .init(width: width, height: nil), font: font, style: .display
                    ).size
                }
                let natural = size(whole, fitting: nil)
                XCTAssertEqual(natural.width, size(formula, fitting: nil).width, accuracy: 0.5)
                XCTAssertEqual(size(whole, fitting: natural.width - 0.5), natural, formula)
            }
        }
    }

    @MainActor
    func testScratchpadMarkerIsHiddenIncludingStreamingPrefixes() {
        let complete = OrbitAskMarkdown.strippingScratchpad(
            from: "Solve $x + 2 = 5$.\n\n[scratchpad]", isStreaming: false)
        XCTAssertEqual(complete.text, "Solve $x + 2 = 5$.")
        XCTAssertTrue(complete.showsScratchpad)

        let trailingSpace = OrbitAskMarkdown.strippingScratchpad(
            from: "Try this:\n[scratchpad]  \n", isStreaming: false)
        XCTAssertEqual(trailingSpace.text, "Try this:")
        XCTAssertTrue(trailingSpace.showsScratchpad)

        for partial in ["[", "[s", "[scratch", "[scratchpad"] {
            let streaming = OrbitAskMarkdown.strippingScratchpad(from: "Work it out.\n\n\(partial)", isStreaming: true)
            XCTAssertEqual(streaming.text, "Work it out.", partial)
            XCTAssertFalse(streaming.showsScratchpad, partial)
        }

        let ordinary = OrbitAskMarkdown.strippingScratchpad(from: "Look at [score].", isStreaming: true)
        XCTAssertEqual(ordinary.text, "Look at [score].")
        XCTAssertFalse(ordinary.showsScratchpad)

        let fenced = "```md\n[scratchpad]\n```"
        XCTAssertEqual(OrbitAskMarkdown.strippingScratchpad(from: fenced, isStreaming: false).text, fenced)
        XCTAssertFalse(OrbitAskMarkdown.strippingScratchpad(from: fenced, isStreaming: false).showsScratchpad)

        let unclosedFence = "```md\n[scratchpad]"
        XCTAssertEqual(
            OrbitAskMarkdown.strippingScratchpad(from: unclosedFence, isStreaming: true).text, unclosedFence)
    }

    @MainActor
    func testChunkedAndStreamingCodeHighlightingMatchesUnchunkedSpans() {
        let swift = OrbitCodeLanguage.named("swift")
        let source = [
            "/* block comment",
            "continues here */",
            "let a = \"\"\"",
            "multi line",
            "\"\"\"",
            "func greet(_ name: String) -> Int { return 42 }",
        ].joined(separator: "\n")

        let whole = swift.spans(in: source).map { "\($0.token):\($0.range.location):\($0.range.length)" }
        var chunkedSpans: [OrbitCodeLanguage.Span] = []
        var state = OrbitCodeLanguage.LexState()
        var utf16Offset = 0
        OrbitCodeLanguage.forEachChunk(in: source, limit: 18) { slice, _ in
            let result = swift.spans(in: slice, from: state, cached: true)
            for span in result.spans {
                let shifted = NSRange(location: span.range.location + utf16Offset, length: span.range.length)
                if let last = chunkedSpans.last, last.token == span.token,
                    NSMaxRange(last.range) == shifted.location
                {
                    chunkedSpans[chunkedSpans.count - 1] = OrbitCodeLanguage.Span(
                        token: last.token,
                        range: NSRange(location: last.range.location, length: last.range.length + shifted.length))
                } else {
                    chunkedSpans.append(OrbitCodeLanguage.Span(token: span.token, range: shifted))
                }
            }
            state = result.endState
            utf16Offset += slice.utf16.count
        }
        let chunked = chunkedSpans.map { "\($0.token):\($0.range.location):\($0.range.length)" }
        XCTAssertEqual(chunked, whole)

        // Streaming incrementally by appending text produces the same attributed string as a full highlight.
        OrbitCodeText.relieveMemoryPressure()
        var streamed: [NSAttributedString] = []
        for end in [20, 35, 55, source.count] {
            streamed = OrbitCodeText.code(String(source.prefix(end)), in: swift, size: 13)
        }
        let combined = NSMutableAttributedString()
        for part in streamed { combined.append(part) }
        OrbitCodeText.relieveMemoryPressure()
        let fresh = NSMutableAttributedString()
        for part in OrbitCodeText.code(source, in: swift, size: 13) { fresh.append(part) }
        XCTAssertTrue(combined.isEqual(to: fresh))
    }

    func testPrewarmPopulatesMarkdownOffMainActor() async {
        OrbitAskMarkdown.relieveMemoryPressure()
        let reply = "Intro.\n\n```swift\nlet x = 1\n```\n\nConclusion."
        await Task.detached(priority: .utility) {
            OrbitAskMarkdown.prewarm(reply)
        }.value
        XCTAssertEqual(OrbitAskMarkdown.pieces(of: reply).count, 3)
    }
}
