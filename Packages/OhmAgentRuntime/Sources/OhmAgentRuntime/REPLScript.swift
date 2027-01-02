import Foundation

/// One tokenization supplies scopes, persistent bindings and possible completion expressions.
/// JavaScriptCore still decides whether the resulting script is valid.
struct REPLScript {
    // MARK: - Static Variables

    private static let regexPrefixKeywords: Set<String> = [
        "return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else",
        "yield", "await",
    ]
    private static let controlFlowKeywords: Set<String> = ["if", "while", "for", "with", "switch", "catch"]
    private static let awaitDeclarationKeywords: Set<String> = ["const", "let", "var", "function", "class"]
    private static let awaitMethodPrefixes: Set<String> = ["async", "get", "set", "static"]
    private static let awaitContinuationKeywords: Set<String> = ["in", "instanceof", "of"]

    // MARK: - Types

    private struct Token {
        let text: String
        let range: Range<Int>
        let depth: Int
        let afterNewline: Bool
        let identifier: Bool
        let endsExpression: Bool
        let closes: Bool
        var partner: Int?
    }

    // MARK: - Variables

    let body: String
    let hasTopLevelAwait: Bool
    private let splits: [Int]
    private let end: Int

    /// Try each depth-0 statement start after the last semicolon, earliest first so multi-line expressions stay intact.
    var returningExpressions: [(head: String, wrapped: String)] {
        let units = Array(body.utf16)
        return splits.compactMap { split in
            let tail = String(decoding: units[split..<end], as: UTF16.self).trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard !tail.isEmpty else { return nil }
            let head = String(decoding: units[..<split], as: UTF16.self)
            return (head, "\(head)\nreturn (\(tail)\n);")
        }
    }

    // MARK: - Initializers

    init(_ source: String) {
        let units = Array(source.utf16)
        let tokens = Self.scan(units)
        hasTopLevelAwait = Self.detectAwait(in: tokens)
        var rewritten: [UInt16] = []
        var cursor = 0
        var candidates: [Int] = []
        var expressionEnd = 0
        for (index, token) in tokens.enumerated() where token.depth == 0 && token.text != ";" {
            let previous = index > 0 ? tokens[index - 1].text : nil
            let start = token.range.lowerBound
            let offset = rewritten.count + start - cursor
            if previous == ";", !token.closes { candidates.removeAll(keepingCapacity: true) }
            if index == 0 || previous == ";" || previous == "}" || token.afterNewline, !token.closes,
                !Self.startsDeclaration(at: index, in: tokens)
            {
                candidates.append(offset)
            }
            if previous == nil || previous == ";" || token.afterNewline, previous != ".",
                ["const", "let", "var"].contains(token.text),
                index + 2 < tokens.count, tokens[index + 1].identifier, tokens[index + 2].text == "="
            {
                rewritten += units[cursor..<start]
                rewritten += "globalThis.".utf16
                cursor = token.range.upperBound
            }
            expressionEnd = rewritten.count + token.range.upperBound - cursor
        }
        rewritten += units[cursor...]
        body = String(decoding: rewritten, as: UTF16.self)
        end = expressionEnd
        splits = candidates
    }

    private static func startsDeclaration(at index: Int, in tokens: [Token]) -> Bool {
        let text = tokens[index].text
        if text == "{" || text == "function" || text == "class" { return true }
        return text == "async" && index + 1 < tokens.count && tokens[index + 1].text == "function"
    }

    // MARK: - Actions - Scopes

    /// Some await expressions are valid synchronous calls, subscripts or arithmetic on an identifier named await.
    private static func detectAwait(in tokens: [Token]) -> Bool {
        var arrows: [Int] = []
        var classDepth: Int?
        var skipThrough = -1
        for (index, token) in tokens.enumerated() where index > skipThrough {
            let previous = index > 0 ? tokens[index - 1] : nil
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            let text = token.text
            while let depth = arrows.last,
                token.depth < depth
                    || (token.depth == depth
                        && (text == "," || text == ";"
                            || (token.afterNewline && previous?.endsExpression == true && !continuesExpression(text))))
            {
                arrows.removeLast()
            }
            if text == "=>", next?.text != "{" { arrows.append(token.depth) }
            if text == "class", previous?.text != ".", next?.text != ":" { classDepth = token.depth }
            if text == "{", let close = token.partner {
                if classDepth == token.depth {
                    classDepth = nil
                    skipThrough = close
                } else if previous?.text == "=>" {
                    skipThrough = close
                } else if previous?.text == ")", let open = previous?.partner,
                    open > 0, !controlFlowKeywords.contains(tokens[open - 1].text),
                    !token.afterNewline || isFunctionHeader(in: tokens, before: open)
                {
                    // A call can end the line before a separate block that still runs at top level.
                    skipThrough = close
                }
            }
            guard arrows.isEmpty, text == "await", previous?.text != ".", let next else { continue }
            if let previous, awaitDeclarationKeywords.contains(previous.text) { return false }
            if next.text == "(", let close = next.partner, close + 1 < tokens.count, tokens[close + 1].text == "{",
                ["{", ",", "*"].contains(previous?.text ?? "") || awaitMethodPrefixes.contains(previous?.text ?? "")
            {
                continue
            }
            // `typeof await + 1` / `typeof await - 1` binds `typeof await` first in JS without referencing an unbound
            // identifier, so keep those synchronous while preserving `await +x`, `await -x`, and `typeof await(x)`.
            if ["(", "[", "`"].contains(next.text) || (["+", "-"].contains(next.text) && previous?.text != "typeof") {
                return true
            }
        }
        return false
    }

    private static func isFunctionHeader(in tokens: [Token], before open: Int) -> Bool {
        var index = open - 1
        if tokens[index].identifier && tokens[index].text != "function" { index -= 1 }
        if index >= 0, tokens[index].text == "*" { index -= 1 }
        return index >= 0 && tokens[index].text == "function"
    }

    private static func continuesExpression(_ text: String) -> Bool {
        if text == "++" || text == "--" { return false }
        return awaitContinuationKeywords.contains(text)
            || text.first.map { "?:.([,;)]}+-*/%<>=!&|^`".contains($0) } == true
    }

    // MARK: - Actions - Lexical scan

    private static func scan(_ units: [UInt16]) -> [Token] {
        var tokens: [Token] = []
        var openings: [Int] = []
        var index = 0
        while index < units.count {
            let trivia = skipTrivia(in: units, from: index)
            index = trivia.index
            guard index < units.count else { break }
            let start = index
            let ch = units[index]
            let next = index + 1 < units.count ? units[index + 1] : 0
            let previous = tokens.last
            var text: String
            var opens = false
            var partner: Int?
            let identifier = isIdentifierStart(ch)
            var ends = (48...57).contains(ch)
            index += 1
            if identifier {
                while index < units.count, isIdentifierPart(units[index]) { index += 1 }
                text = String(decoding: units[start..<index], as: UTF16.self)
                ends = !awaitDeclarationKeywords.contains(text) && !regexPrefixKeywords.contains(text)
            } else {
                text = String(decoding: units[start..<index], as: UTF16.self)
                switch text {
                case "'", "\"":
                    index = skipQuotedString(in: units, from: start)
                    ends = true
                case "/"
                where (previous?.endsExpression != true && previous?.text != ".")
                    || (previous?.text == "}" && trivia.sawNewline):
                    index = skipRegexLiteral(in: units, from: start)
                    while index < units.count, isIdentifierPart(units[index]) { index += 1 }
                    ends = true
                case "`":
                    (index, opens) = skipTemplateChunk(in: units, from: index)
                    ends = !opens
                case "(", "[", "{":
                    opens = true
                case ")", "]", "}":
                    if let open = openings.popLast() {
                        tokens[open].partner = tokens.count
                        partner = open
                        if tokens[open].text == "`" {
                            (index, opens) = skipTemplateChunk(in: units, from: index)
                            text = "`"
                        }
                    }
                    // A statement can start with a regex after a control condition or its block.
                    ends = !opens
                    if let open = partner, open > 0 {
                        let before = tokens[open - 1]
                        if text == ")" && controlFlowKeywords.contains(before.text) {
                            ends = false
                        } else if text == "}",
                            (before.text == ")" && !before.endsExpression)
                                || before.text == "else" || before.text == "do"
                        {
                            ends = false
                        }
                    }
                case "=", "+", "-":
                    if next == ch || (text == "=" && Unicode.Scalar(next) == ">") || Unicode.Scalar(next) == "=" {
                        index += 1
                        text = String(decoding: units[start..<index], as: UTF16.self)
                        ends = text == "++" || text == "--"
                    }
                default: break
                }
            }
            tokens.append(
                Token(
                    text: text, range: start..<index, depth: openings.count,
                    afterNewline: trivia.sawNewline, identifier: identifier, endsExpression: ends,
                    closes: partner != nil, partner: partner))
            if opens { openings.append(tokens.count - 1) }
        }
        return tokens
    }

    private static func isLineTerminator(_ unit: UInt16) -> Bool {
        unit == 0x000A || unit == 0x000D || unit == 0x2028 || unit == 0x2029
    }

    private static func skipTrivia(in s: [UInt16], from start: Int) -> (index: Int, sawNewline: Bool) {
        let slash = UInt16(UInt8(ascii: "/"))
        let star = UInt16(UInt8(ascii: "*"))
        let space = UInt16(UInt8(ascii: " "))
        let tab = UInt16(UInt8(ascii: "\t"))
        var i = start
        var sawNewline = false
        while i < s.count {
            let ch = s[i]
            let next = i + 1 < s.count ? s[i + 1] : 0
            if ch == space || ch == tab {
                i += 1
            } else if isLineTerminator(ch) {
                sawNewline = true
                i += 1
            } else if ch == slash && next == slash {
                i += 2
                while i < s.count, !isLineTerminator(s[i]) { i += 1 }
            } else if ch == slash && next == star {
                i += 2
                while i + 1 < s.count, !(s[i] == star && s[i + 1] == slash) {
                    if isLineTerminator(s[i]) { sawNewline = true }
                    i += 1
                }
                i = min(i + 2, s.count)
            } else {
                break
            }
        }
        return (i, sawNewline)
    }

    private static func skipQuotedString(in s: [UInt16], from quoteIndex: Int) -> Int {
        let quote = s[quoteIndex]
        let bs = UInt16(UInt8(ascii: "\\"))
        var i = quoteIndex + 1
        while i < s.count {
            if s[i] == bs {
                i += 2
            } else if s[i] == quote {
                return i + 1
            } else {
                i += 1
            }
        }
        return s.count
    }

    private static func skipTemplateChunk(in s: [UInt16], from start: Int) -> (index: Int, openedExpression: Bool) {
        let bs = UInt16(UInt8(ascii: "\\"))
        let backtick = UInt16(UInt8(ascii: "`"))
        let dollar = UInt16(UInt8(ascii: "$"))
        let lbrace = UInt16(UInt8(ascii: "{"))
        var i = start
        while i < s.count {
            if s[i] == bs {
                i += 2
            } else if s[i] == backtick {
                return (i + 1, false)
            } else if s[i] == dollar && i + 1 < s.count && s[i + 1] == lbrace {
                return (i + 2, true)
            } else {
                i += 1
            }
        }
        return (s.count, false)
    }

    private static func skipRegexLiteral(in s: [UInt16], from slashIndex: Int) -> Int {
        let bs = UInt16(UInt8(ascii: "\\"))
        let slash = UInt16(UInt8(ascii: "/"))
        let lbr = UInt16(UInt8(ascii: "["))
        let rbr = UInt16(UInt8(ascii: "]"))
        var inClass = false
        var i = slashIndex + 1
        while i < s.count, !isLineTerminator(s[i]), inClass || s[i] != slash {
            switch s[i] {
            case bs: i += 1
            case lbr: inClass = true
            case rbr: inClass = false
            default: break
            }
            i += 1
        }
        return min(i + 1, s.count)
    }

    private static func isIdentifierStart(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        let ch = Character(scalar)
        return ch.isLetter || ch == "_" || ch == "$"
    }

    private static func isIdentifierPart(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        let ch = Character(scalar)
        return ch.isLetter || ch.isNumber || ch == "_" || ch == "$"
    }

}
