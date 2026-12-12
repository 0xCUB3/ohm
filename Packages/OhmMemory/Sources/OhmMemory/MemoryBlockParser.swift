import Foundation

/// A parsed `^block-id` card inside a Markdown memory file, retaining exact UTF-8 byte ranges
/// so single-card edits and deletions preserve surrounding frontmatter, whitespace, and lines byte-for-byte.
public struct MemoryBlock: Sendable, Equatable, Hashable {
    public let id: String
    public let content: String
    public let rawMarkdown: String
    public let hostSection: String?
    /// Exact UTF-8 byte range of the block's Markdown bytes (excluding any trailing newline).
    public let byteRange: Range<Int>
    /// Exact UTF-8 byte range to remove when forgetting this block (includes a single trailing newline when appropriate).
    public let removalByteRange: Range<Int>

    public init(
        id: String,
        content: String,
        rawMarkdown: String,
        hostSection: String?,
        byteRange: Range<Int>,
        removalByteRange: Range<Int>
    ) {
        self.id = id
        self.content = content
        self.rawMarkdown = rawMarkdown
        self.hostSection = hostSection
        self.byteRange = byteRange
        self.removalByteRange = removalByteRange
    }
}

public enum MemoryBlockParserError: Error, Sendable, Equatable {
    case blockNotFound(String)
    case invalidBlockID(String)
    case invalidUTF8
}

/// Lossless parser and patcher for Markdown files containing `^block-id` cards.
public enum MemoryBlockParser {
    private struct LineSpan {
        let startByte: Int
        /// Excludes the `\n` or `\r\n` terminator, so CRLF patches keep their `\r`.
        let endByteWithoutNewline: Int
        let endByteWithNewline: Int
        let text: String
    }

    public static func isValidBlockID(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        var scalars = id.unicodeScalars.makeIterator()
        guard let first = scalars.next(), isAlphaNum(first) else { return false }
        while let s = scalars.next() {
            if !(isAlphaNum(s) || s == "_" || s == "-") { return false }
        }
        return true
    }

    /// Parses all `^block-id` cards in `data`, tracking active `## host: <exact-host>` sections.
    /// Closed fenced code blocks are opaque (their `#`, `## host:`, blank, or `^id`-looking lines are code, not
    /// structure), and thematic breaks (`---`, `***`) and list items end a pending multi-line card like headings do.
    public static func parse(_ data: Data) -> [MemoryBlock] {
        let lines = splitLines(data)
        guard !lines.isEmpty else { return [] }
        let longestClosingRunAfter = closingFenceRunsAfter(lines)

        var index = 0
        // Skip optional YAML frontmatter at byte 0.
        if lines[0].text == "---" {
            var closing = 1
            while closing < lines.count {
                let trimmed = lines[closing].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed == "---" || trimmed == "..." {
                    index = closing + 1
                    break
                }
                closing += 1
            }
        }

        var currentHostSection: String?
        var blocks: [MemoryBlock] = []
        var pendingStartIndex: Int?
        var openFence: Substring?

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)

            if let fence = openFence {
                if let run = fenceRun(trimmed), run.count == trimmed.count, run.first == fence.first, run.count >= fence.count {
                    openFence = nil
                }
                index += 1
                continue
            }

            // Unclosed fences stay plain text so a stray ``` never hides every later card.
            if let run = fenceRun(trimmed), longestClosingRunAfter[index][run.first!, default: 0] >= run.count {
                openFence = run
                if pendingStartIndex == nil { pendingStartIndex = index }
                index += 1
                continue
            }

            if trimmed.isEmpty || isThematicBreak(trimmed) {
                pendingStartIndex = nil
                index += 1
                continue
            }

            if let host = parseHostHeader(trimmed) {
                currentHostSection = host
                pendingStartIndex = nil
                index += 1
                continue
            }

            if trimmed.hasPrefix("#") {
                pendingStartIndex = nil
                index += 1
                continue
            }

            // A new list item never continues the previous one, so an appended `- card ^id` cannot swallow (and a
            // later forget cannot delete) a user's un-ID'd note line above it.
            if trimmed.range(of: #"^(?:[-*+]|[0-9]{1,9}[.)])[ \t]"#, options: .regularExpression) != nil {
                pendingStartIndex = nil
            }

            if let (bodyLine, blockID) = splitTrailingBlockID(line.text) {
                let startLineIdx = pendingStartIndex ?? index
                let startByte = lines[startLineIdx].startByte
                let endByte = line.endByteWithoutNewline
                let removalEndByte = line.endByteWithNewline

                var contentParts: [String] = []
                for idx in startLineIdx..<index {
                    contentParts.append(lines[idx].text)
                }
                if !bodyLine.isEmpty {
                    contentParts.append(bodyLine)
                }
                let content = contentParts.joined(separator: "\n")
                let rawMarkdown = String(decoding: data[startByte..<endByte], as: UTF8.self)

                blocks.append(
                    MemoryBlock(
                        id: blockID,
                        content: content,
                        rawMarkdown: rawMarkdown,
                        hostSection: currentHostSection,
                        byteRange: startByte..<endByte,
                        removalByteRange: startByte..<removalEndByte
                    )
                )
                pendingStartIndex = nil
            } else if pendingStartIndex == nil {
                pendingStartIndex = index
            }

            index += 1
        }

        return blocks
    }

    /// Replaces only the target block's content bytes while preserving its `^block-id`
    /// and leaving every other byte in the file (frontmatter, whitespace, comments, other blocks) identical.
    public static func patchBlock(in data: Data, id: String, newContent: String) throws -> Data {
        guard isValidBlockID(id) else {
            throw MemoryBlockParserError.invalidBlockID(id)
        }
        guard let block = parse(data).first(where: { $0.id == id }) else {
            throw MemoryBlockParserError.blockNotFound(id)
        }
        let cleaned = newContent.trimmingCharacters(in: .newlines)
        let replacementText = cleaned.isEmpty ? "^\(id)" : "\(cleaned) ^\(id)"
        guard let replacementData = replacementText.data(using: .utf8) else {
            throw MemoryBlockParserError.invalidUTF8
        }
        var updated = Data()
        updated.reserveCapacity(data.count - block.byteRange.count + replacementData.count)
        updated.append(data[..<block.byteRange.lowerBound])
        updated.append(replacementData)
        updated.append(data[block.byteRange.upperBound...])
        return updated
    }

    /// Removes only the target block's byte range, leaving all other bytes untouched.
    public static func removeBlock(in data: Data, id: String) throws -> Data {
        guard let block = parse(data).first(where: { $0.id == id }) else {
            throw MemoryBlockParserError.blockNotFound(id)
        }
        var updated = Data()
        updated.reserveCapacity(data.count - block.removalByteRange.count)
        updated.append(data[..<block.removalByteRange.lowerBound])
        updated.append(data[block.removalByteRange.upperBound...])
        return updated
    }

    /// Parses a `## host: <exact-host>` heading and normalizes it (lowercased, trailing dot stripped).
    public static func parseHostHeader(_ trimmedLine: String) -> String? {
        guard trimmedLine.hasPrefix("##") else { return nil }
        let rest = trimmedLine.dropFirst(2).trimmingCharacters(in: .whitespaces)
        let lower = rest.lowercased()
        guard lower.hasPrefix("host:") else { return nil }
        var host = rest.dropFirst(5).trimmingCharacters(in: .whitespaces).lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    private static func splitLines(_ data: Data) -> [LineSpan] {
        var result: [LineSpan] = []
        let bytes = Array(data)
        var lineStart = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x0A { // '\n'
                let endWithoutCR = (i > lineStart && bytes[i - 1] == 0x0D) ? (i - 1) : i
                let text = String(decoding: bytes[lineStart..<endWithoutCR], as: UTF8.self)
                result.append(
                    LineSpan(
                        startByte: lineStart,
                        endByteWithoutNewline: endWithoutCR,
                        endByteWithNewline: i + 1,
                        text: text
                    )
                )
                lineStart = i + 1
            }
            i += 1
        }
        if lineStart < bytes.count {
            let text = String(decoding: bytes[lineStart..<bytes.count], as: UTF8.self)
            result.append(
                LineSpan(
                    startByte: lineStart,
                    endByteWithoutNewline: bytes.count,
                    endByteWithNewline: bytes.count,
                    text: text
                )
            )
        }
        return result
    }

    /// The leading run of 3+ backticks or tildes that opens (or closes) a fenced code block, if any.
    private static func fenceRun(_ trimmed: String) -> Substring? {
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let run = trimmed.prefix { $0 == marker }
        guard run.count >= 3, marker == "~" || !trimmed[run.endIndex...].contains("`") else { return nil }
        return run
    }

    /// For each line, the longest bare closing fence run per marker on any later line, so openers know in O(1)
    /// whether they ever close.
    private static func closingFenceRunsAfter(_ lines: [LineSpan]) -> [[Character: Int]] {
        var result = Array(repeating: [Character: Int](), count: lines.count)
        var longest: [Character: Int] = [:]
        for index in lines.indices.reversed() {
            result[index] = longest
            let trimmed = lines[index].text.trimmingCharacters(in: .whitespaces)
            if let run = fenceRun(trimmed), run.count == trimmed.count {
                longest[run.first!] = max(longest[run.first!, default: 0], run.count)
            }
        }
        return result
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        guard let marker = trimmed.first, "-*_".contains(marker) else { return false }
        let compact = trimmed.filter { $0 != " " && $0 != "\t" }
        return compact.count >= 3 && compact.allSatisfy { $0 == marker }
    }

    /// Linear scan (no regex) so a line padded with thousands of spaces cannot trigger quadratic backtracking.
    private static func splitTrailingBlockID(_ line: String) -> (body: String, id: String)? {
        let trimmedEnd = dropTrailingBlanks(line[...])
        guard let caret = trimmedEnd.lastIndex(of: "^") else { return nil }
        let idPart = String(trimmedEnd[trimmedEnd.index(after: caret)...])
        guard isValidBlockID(idPart) else { return nil }
        let beforeCaret = trimmedEnd[..<caret]
        guard beforeCaret.isEmpty || beforeCaret.last == " " || beforeCaret.last == "\t" else { return nil }
        return (String(dropTrailingBlanks(beforeCaret)), idPart)
    }

    private static func dropTrailingBlanks(_ text: Substring) -> Substring {
        var text = text
        while text.last == " " || text.last == "\t" { text.removeLast() }
        return text
    }

    private static func isAlphaNum(_ s: UnicodeScalar) -> Bool {
        (s.value >= 48 && s.value <= 57) ||
        (s.value >= 65 && s.value <= 90) ||
        (s.value >= 97 && s.value <= 122)
    }
}
