import Foundation

/// Single-pass lexical coloring rules for fenced code blocks and files.
struct OrbitCodeLanguage: Sendable {
    // MARK: - Static Variables

    private static let cKeywords = words(
        "auto break case catch class const constexpr continue default delete do else enum explicit export extern final "
            + "for friend goto if inline namespace new noexcept operator override private protected public return "
            + "sizeof static struct switch template this throw try typedef typename union using virtual volatile while "
            + "abstract as assert async await base boolean byte char checked decimal double event extends finally "
            + "fixed float foreach function get implements implicit import in instanceof int interface internal is "
            + "let lock long module native object out package params partial readonly record ref sealed set short "
            + "signed string super synchronized throws transient type typeof uint ulong unsigned var void when where "
            + "yield bool of from satisfies keyof declare")
    private static let swiftKeywords = words(
        "actor any as associatedtype async await borrowing break case catch class consuming continue convenience "
            + "default defer deinit do else enum extension fallthrough fileprivate final for func get guard if "
            + "import in indirect infix init inout internal is isolated lazy let mutating nonisolated nonmutating "
            + "open operator optional override package postfix precedencegroup prefix private protocol public repeat "
            + "required rethrows return self Self sending set some static struct subscript super switch throw throws "
            + "try typealias unowned var weak where while willSet didSet")
    private static let rustKeywords = words(
        "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move "
            + "mut pub ref return self Self static struct super trait type unsafe use where while macro_rules chan "
            + "defer fallthrough func go goto import interface map package range select switch var default case fun "
            + "val when object companion data sealed open override internal private protected public by init is "
            + "lateinit")
    private static let pythonKeywords = words(
        "and as assert async await break class continue def del elif else except finally for from global if import "
            + "in is lambda match case nonlocal not or pass raise return try while with yield self cls")
    private static let rubyKeywords = words(
        "alias and begin break case class def defined do else elsif end ensure for if in module next not or redo "
            + "rescue retry return self super then undef unless until when while yield require require_relative "
            + "attr_accessor attr_reader local function repeat until elseif")
    private static let sqlKeywords = words(
        "add all alter and as asc begin between by case check column commit constraint create cross database default "
            + "delete desc distinct drop else end exists foreign from full group having if in index inner insert into "
            + "is join key left like limit not null offset on or order outer primary references returning right "
            + "rollback select set table then transaction union unique update using values view when where with")
    private static let shellKeywords = words(
        "if then else elif fi for while until do done case esac in function select time coproc { } [[ ]] !")
    private static let constants = words(
        "true false null nil None True False undefined NaN YES NO nullptr TRUE FALSE NULL iota Infinity")
    private static let plain = OrbitCodeLanguage([])
    private static let all: [OrbitCodeLanguage] = [
        .init(["swift"], quotes: ["\"\"\"", "\""], keywords: swiftKeywords),
        .init(
            [
                "js", "jsx", "ts", "tsx", "javascript", "typescript", "mjs", "cjs", "mts", "node", "java", "c", "h",
                "cpp", "cc", "hpp", "cxx", "c++", "m", "mm", "objc", "objective-c", "cs", "csharp", "c#", "php", "dart",
                "scala", "glsl", "metal", "wgsl", "proto", "groovy", "gradle", "solidity", "zig",
            ], quotes: ["`", "\"", "'"], keywords: cKeywords),
        .init(
            ["rs", "rust", "go", "golang", "kt", "kts", "kotlin"], quotes: ["\"\"\"", "`", "\""],
            keywords: rustKeywords),
        .init(
            ["py", "python", "python3", "pyi", "ipynb", "r", "jl", "julia", "starlark", "bzl"], comments: ["#"],
            block: nil, quotes: ["\"\"\"", "'''", "\"", "'"], keywords: pythonKeywords),
        .init(
            ["rb", "ruby", "elixir", "ex", "exs", "crystal", "perl", "pl"], comments: ["#"], block: nil,
            quotes: ["\"", "'", "`"], keywords: rubyKeywords),
        .init(["lua"], comments: ["--"], block: nil, quotes: ["\"", "'"], keywords: rubyKeywords),
        .init(
            ["sql", "psql", "sqlite", "mysql"], comments: ["--"], quotes: ["'", "\""], keywords: sqlKeywords,
            ignoresCase: true),
        .init(
            [
                "sh", "bash", "zsh", "fish", "shell", "shellscript", "console", "terminal", "command", "dockerfile",
                "make",
            ], .shell, comments: ["#"], block: nil, quotes: ["\"", "'", "`"], keywords: shellKeywords),
        .init(["json", "jsonc", "json5", "jsonl", "ndjson", "xcstrings"], .keyed, quotes: ["\""]),
        .init(
            ["yaml", "yml", "toml", "ini", "conf", "cfg", "env", "properties", "xcconfig", "gitconfig"], .keyed,
            comments: ["#", ";"], block: nil, quotes: ["\"", "'"]),
        .init(["css", "scss", "sass", "less"], .keyed, comments: [], quotes: ["\"", "'"]),
        .init(
            ["html", "xml", "svg", "vue", "svelte", "plist", "xhtml", "htm", "astro", "storyboard", "entitlements"],
            .markup, comments: [], block: ("<!--", "-->"), quotes: ["\"", "'"]),
        .init(["diff", "patch"], .diff, comments: [], block: nil),
        .init(["md", "markdown", "mdx"], .markdown, comments: [], block: nil),
    ]
    private static let byName = Dictionary(
        all.flatMap { language in language.names.map { ($0, language) } }, uniquingKeysWith: { first, _ in first })

    // MARK: - Types

    enum Token: Sendable {
        case comment, string, keyword, number, type, function, key, added, removed
    }
    struct Span: Sendable {
        let token: Token
        /// UTF-16 range matching `NSString` indexing.
        let range: NSRange
    }
    private enum Form: Sendable { case code, shell, keyed, markup, markdown, diff }

    // MARK: - Variables

    var id: String { names.first ?? "" }
    private let names: [String]
    private let comments: [[UInt16]]
    private let block: (open: [UInt16], close: [UInt16])?
    private let quotes: [[UInt16]]
    private let keywords: Set<String>
    private let ignoresCase: Bool
    private let form: Form

    // MARK: - Initializers

    private init(
        _ names: [String], _ form: Form = .code, comments: [String] = ["//"], block: (String, String)? = ("/*", "*/"),
        quotes: [String] = [], keywords: Set<String> = [], ignoresCase: Bool = false
    ) {
        self.names = names
        self.comments = comments.map { Array($0.utf16) }
        self.block = block.map { (Array($0.0.utf16), Array($0.1.utf16)) }
        self.quotes = quotes.map { Array($0.utf16) }
        self.keywords = keywords
        self.ignoresCase = ignoresCase
        self.form = form
    }

    // MARK: - Actions

    /// Resolves the language named by a fence info string, e.g. `swift title="App.swift"`.
    static func named(_ name: String?) -> OrbitCodeLanguage {
        guard let name, let start = name.firstIndex(where: { !isFenceSeparator($0) }) else { return plain }
        let end = name[start...].firstIndex(where: isFenceSeparator) ?? name.endIndex
        return byName[name[start..<end].lowercased()] ?? plain
    }

    /// Resolves the language of a file from its path.
    static func ofFile(_ path: String) -> OrbitCodeLanguage {
        let name = (path as NSString).lastPathComponent.lowercased()
        return byName[(name as NSString).pathExtension] ?? byName[name.replacing("makefile", with: "make")] ?? plain
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// Returns syntax-highlighting spans for `code` in order.
    func spans(in code: String) -> [Span] {
        let text = Array(code.utf16)
        return switch form {
        case .diff: lineSpans(in: text) { $0 == 0x2B ? .added : $0 == 0x2D ? .removed : $0 == 0x40 ? .keyword : nil }
        case .markdown: lineSpans(in: text) { $0 == 0x23 ? .keyword : $0 == 0x3E ? .comment : nil }
        case .code, .shell, .keyed, .markup: names.isEmpty ? [] : scan(text)
        }
    }

    private func lineSpans(in text: [UInt16], _ token: (UInt16) -> Token?) -> [Span] {
        var spans: [Span] = []
        var start = 0
        while start < text.count {
            let end = text[start...].firstIndex(of: 0x0A) ?? text.count
            if end > start, let token = token(text[start]) {
                spans.append(Span(token: token, range: NSRange(location: start, length: end - start)))
            }
            start = end + 1
        }
        return spans
    }

    private func scan(_ text: [UInt16]) -> [Span] {
        var spans: [Span] = []
        var i = 0
        var expectsName = true
        var isInTag = false
        func add(_ token: Token, _ start: Int, _ end: Int) {
            if end > start { spans.append(Span(token: token, range: NSRange(location: start, length: end - start))) }
        }
        func has(_ mark: [UInt16], at index: Int) -> Bool {
            index + mark.count <= text.count && text[index..<index + mark.count].elementsEqual(mark)
        }
        func past(_ mark: [UInt16], from start: Int, escapes: Bool = false, stopsAtLine: Bool = false) -> Int {
            var j = start
            while j < text.count {
                if escapes, text[j] == 0x5C {
                    j += 2
                } else if has(mark, at: j) {
                    return j + mark.count
                } else if stopsAtLine, text[j] == 0x0A {
                    return j
                } else {
                    j += 1
                }
            }
            return text.count
        }
        func next(from index: Int) -> UInt16? {
            var j = index
            while j < text.count, text[j] == 0x20 || text[j] == 0x09 { j += 1 }
            return j < text.count ? text[j] : nil
        }

        while i < text.count {
            let unit = text[i]
            if let block, has(block.open, at: i) {
                let end = past(block.close, from: i + block.open.count)
                add(.comment, i, end)
                i = end
                continue
            }
            let startsWord = i == 0 || Self.isSpace(text[i - 1]) || (form == .code && text[i - 1] != 0x3A)
            if startsWord, comments.contains(where: { has($0, at: i) }) {
                let end = text[i...].firstIndex(of: 0x0A) ?? text.count
                add(.comment, i, end)
                i = end
                continue
            }
            if form != .markup || isInTag, let quote = quotes.first(where: { has($0, at: i) }) {
                let isWhole = quote.count == 3 || unit == 0x60 || form == .shell
                let end = past(
                    quote, from: i + quote.count, escapes: !(form == .shell && unit == 0x27), stopsAtLine: !isWhole)
                add(form == .keyed && next(from: end) == 0x3A ? .key : .string, i, end)
                i = end
                expectsName = false
                continue
            }
            if form == .markup {
                if unit == 0x3C {
                    isInTag = true
                    expectsName = true
                } else if unit == 0x3E {
                    isInTag = false
                }
            } else if form == .shell {
                if unit == 0x24 {
                    var end = i + 1
                    if end < text.count, text[end] == 0x7B {
                        end = text[end...].firstIndex(of: 0x7D).map { $0 + 1 } ?? text.count
                    } else {
                        while end < text.count, Self.isWord(text[end]) { end += 1 }
                    }
                    if end > i + 1 { add(.type, i, end) }
                    i = max(end, i + 1)
                    expectsName = text[i - 1] == 0x24
                    continue
                }
                if Self.isShellOp(unit) || unit == 0x3E || unit == 0x3C {
                    if unit != 0x0A { add(.keyword, i, i + 1) }
                    if Self.isShellOp(unit), unit != 0x0A || i == 0 || text[i - 1] != 0x5C { expectsName = true }
                    i += 1
                    continue
                }
            }
            guard Self.isWord(unit) || (form == .shell && !Self.isSpace(unit) && !Self.isShellRedirectOrClose(unit))
            else {
                i += 1
                continue
            }
            var end = i + 1
            while end < text.count {
                let nextUnit = text[end]
                let joins =
                    form == .shell
                    ? !Self.isShellWordBreak(nextUnit)
                    : Self.isWord(nextUnit) || (nextUnit == 0x2D && (form == .markup || form == .keyed))
                        || (nextUnit == 0x2E && Self.isDigit(text[i]) && end + 1 < text.count
                            && Self.isDigit(text[end + 1]))
                guard joins else { break }
                end += 1
            }
            switch form {
            case .shell where expectsName:
                if let eq = text[i..<end].firstIndex(of: 0x3D) {
                    add(.type, i, eq)
                } else {
                    let word = String(decoding: text[i..<end], as: UTF16.self)
                    let isKeyword = keywords.contains(word)
                    add(isKeyword ? .keyword : .function, i, end)
                    expectsName = isKeyword && word != "in" && word != "for"
                }
            case .markup where isInTag:
                add(expectsName ? .keyword : .key, i, end)
                expectsName = false
            case .keyed:
                let mark = next(from: end)
                if mark == 0x3A || mark == 0x3D {
                    add(.key, i, end)
                } else if Self.constants.contains(String(decoding: text[i..<end], as: UTF16.self)) {
                    add(.keyword, i, end)
                } else if Self.isDigit(text[i]) {
                    add(.number, i, end)
                }
            case .code:
                let word = String(decoding: text[i..<end], as: UTF16.self)
                if keywords.contains(ignoresCase ? word.lowercased() : word) || Self.constants.contains(word) {
                    if i == 0 || text[i - 1] != 0x2E { add(.keyword, i, end) }
                } else if Self.isDigit(text[i]) {
                    add(.number, i, end)
                } else if end < text.count, text[end] == 0x28 {
                    add(.function, i, end)
                } else if word.first?.isUppercase == true {
                    add(.type, i, end)
                }
            case .shell, .markup, .markdown, .diff: break
            }
            i = end
        }
        return spans
    }

    private static func isFenceSeparator(_ ch: Character) -> Bool {
        ch.isWhitespace || ch == ":" || ch == "{" || ch == ","
    }
    private static func isDigit(_ u: UInt16) -> Bool { u >= 0x30 && u <= 0x39 }
    private static func isSpace(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D }
    private static func isWord(_ u: UInt16) -> Bool {
        isDigit(u) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F || u > 0x7F || u == 0x40
    }
    private static func isShellOp(_ u: UInt16) -> Bool { u == 0x7C || u == 0x26 || u == 0x3B || u == 0x0A || u == 0x28 }
    private static func isShellRedirectOrClose(_ u: UInt16) -> Bool { u == 0x3E || u == 0x3C || u == 0x29 }
    private static func isShellWordBreak(_ u: UInt16) -> Bool {
        isSpace(u) || isShellOp(u) || isShellRedirectOrClose(u) || u == 0x22 || u == 0x27 || u == 0x60 || u == 0x24
    }
}
