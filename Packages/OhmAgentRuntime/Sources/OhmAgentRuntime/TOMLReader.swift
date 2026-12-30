import Foundation

/// Reads the tables of a TOML file, such as Codex's `config.toml`, and says which of them it couldn't read in full.
struct TOMLReader {
    // MARK: - Types

    indirect enum Value: Equatable {
        case text(String)
        /// A number or a date, as it is written.
        case literal(String)
        case bool(Bool)
        case array([Value])
        case table([String: Value])
        /// JSON's, since the agents' JSON configs are read into these values too.
        case null

        var text: String? { if case .text(let text) = self { text } else { nil } }
        var bool: Bool? { if case .bool(let bool) = self { bool } else { nil } }
        var array: [Value]? { if case .array(let array) = self { array } else { nil } }
        var table: [String: Value]? { if case .table(let table) = self { table } else { nil } }

        /// Any single value as text.
        var scalar: String? {
            switch self {
            case .text(let text), .literal(let text): text
            case .bool(let bool): String(bool)
            case .array, .table, .null: nil
            }
        }

        /// Puts `value` at `path`, making the tables on the way. Answers false when something else stands there.
        mutating func set(_ value: Value, at path: ArraySlice<String>) -> Bool {
            guard let key = path.first, var table else { return false }
            if path.count == 1 {
                if let old = table[key] { return old.table != nil && value == .table([:]) }
                table[key] = value
            } else {
                var child = table[key] ?? .table([:])
                guard child.set(value, at: path.dropFirst()) else { return false }
                table[key] = child
            }
            self = .table(table)
            return true
        }
    }

    struct Document {
        fileprivate(set) var root = Value.table([:])
        /// Where a line couldn't be read. An empty path stands for the whole file.
        fileprivate var malformed: [[String]] = []

        /// Whether anything at, in or around `path` couldn't be read, so what was read of it may be only a part.
        func isMalformed(at path: [String]) -> Bool {
            malformed.contains { zip($0, path).allSatisfy(==) }
        }
    }

    private struct Unreadable: Error {}

    // MARK: - Static Variables

    static let bareKeyCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    private static let escapes: [Unicode.Scalar: Unicode.Scalar] = [
        "n": "\n", "t": "\t", "r": "\r", "b": "\u{8}", "f": "\u{C}", "e": "\u{1B}", "\"": "\"", "\\": "\\",
    ]
    private static let maxDepth = 32

    // MARK: - Variables

    private let scalars: [Unicode.Scalar]
    private var index = 0
    private var depth = 0
    private var isInLongString = false

    private var next: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

    // MARK: - Initializers

    private init(_ text: String) {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        scalars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)
    }

    // MARK: - Actions - Reading

    static func read(_ text: String) -> Document {
        var reader = TOMLReader(text)
        return reader.document()
    }

    private mutating func document() -> Document {
        var document = Document()
        var headers: Set<[String]> = []
        /// The table the lines go to, and whether it is one of an array of tables, which nothing here needs.
        var (table, isSkipped): ([String], Bool) = ([], false)
        while true {
            skipBlank()
            guard next != nil else { return document }
            let start = index
            var path = table
            do {
                if take("[") {
                    // What follows a header that can't be read could belong to any table.
                    (path, table, isSkipped) = ([], [], true)
                    let isArray = take("[")
                    let header = try key()
                    guard take("]"), !isArray || take("]"), isAtLineEnd() else { throw Unreadable() }
                    (path, table, isSkipped) = (header, header, isArray)
                    guard isArray || headers.insert(header).inserted && document.root.set(.table([:]), at: header[...])
                    else { throw Unreadable() }
                } else {
                    path += try key()
                    guard take("=") else { throw Unreadable() }
                    let value = try value()
                    guard isAtLineEnd(), isSkipped || document.root.set(value, at: path[...]) else {
                        throw Unreadable()
                    }
                }
            } catch {
                document.malformed.append(path)
                // Where the string ends is anyone's guess, and its text may look like a table.
                guard !isInLongString else {
                    document.malformed.append([])
                    return document
                }
                index = start
            }
            skipLine()
        }
    }

    private mutating func key() throws -> [String] {
        var path: [String] = []
        repeat {
            skipSpaces()
            if next == "\"" || next == "'" {
                path.append(try string())
            } else {
                let start = index
                while let next, Self.bareKeyCharacters.contains(next) { index += 1 }
                guard index > start else { throw Unreadable() }
                path.append(text(from: start))
            }
            skipSpaces()
        } while take(".")
        return path
    }

    private mutating func value() throws -> Value {
        skipSpaces()
        depth += 1
        defer { depth -= 1 }
        guard depth < Self.maxDepth else { throw Unreadable() }
        if next == "\"" || next == "'" { return .text(try string()) }
        if take("[") {
            var items: [Value] = []
            while true {
                skipBlank()
                if take("]") { return .array(items) }
                items.append(try value())
                skipBlank()
                guard take(",") || next == "]" else { throw Unreadable() }
            }
        }
        if take("{") {
            var table = Value.table([:])
            while true {
                skipBlank()
                if take("}") { return table }
                let path = try key()
                guard take("="), table.set(try value(), at: path[...]) else { throw Unreadable() }
                skipBlank()
                guard take(",") || next == "}" else { throw Unreadable() }
            }
        }
        let start = index
        while let next, !",]}#\n".unicodeScalars.contains(next) { index += 1 }
        let word = text(from: start).trimmingCharacters(in: .whitespaces)
        if let bool = Bool(word) { return .bool(bool) }
        guard word.wholeMatch(of: /[+\-]?(\d[\w:.+\- ]*|inf|nan)/) != nil else { throw Unreadable() }
        return .literal(word)
    }

    private mutating func string() throws -> String {
        guard let quote = next else { throw Unreadable() }
        let isLong = index + 2 < scalars.count && scalars[index + 1] == quote && scalars[index + 2] == quote
        isInLongString = isLong
        index += isLong ? 3 : 1
        if isLong, next == "\n" { index += 1 }
        var out = String.UnicodeScalarView()
        while let scalar = next {
            index += 1
            if scalar == quote {
                guard isLong else { return String(out) }
                guard index + 1 < scalars.count, scalars[index] == quote, scalars[index + 1] == quote else {
                    out.append(scalar)
                    continue
                }
                index += 2
                // Up to two quotes may stand right before the closing three.
                while next == quote {
                    out.append(quote)
                    index += 1
                }
                isInLongString = false
                return String(out)
            }
            if scalar == "\n", !isLong { throw Unreadable() }
            if scalar == "\\", quote == "\"" { try escape(into: &out, isLong: isLong) } else { out.append(scalar) }
        }
        throw Unreadable()
    }

    private mutating func escape(into out: inout String.UnicodeScalarView, isLong: Bool) throws {
        guard let code = next else { throw Unreadable() }
        index += 1
        if let plain = Self.escapes[code] { return out.append(plain) }
        if let length = ["x": 2, "u": 4, "U": 8][code] {
            guard index + length <= scalars.count,
                let scalar = UInt32(String(String.UnicodeScalarView(scalars[index..<index + length])), radix: 16)
                    .flatMap(Unicode.Scalar.init)
            else { throw Unreadable() }
            index += length
            return out.append(scalar)
        }
        // A backslash at the end of a line joins it to the next text.
        guard isLong, code == "\n" || code == " " || code == "\t" else { throw Unreadable() }
        while let next, next == " " || next == "\t" || next == "\n" { index += 1 }
    }

    // MARK: - Actions - Moving

    private func text(from start: Int) -> String { String(String.UnicodeScalarView(scalars[start..<index])) }

    private mutating func take(_ scalar: Unicode.Scalar) -> Bool {
        guard next == scalar else { return false }
        index += 1
        return true
    }

    private mutating func isAtLineEnd() -> Bool {
        skipSpaces()
        return next == nil || next == "\n" || next == "#"
    }

    private mutating func skipSpaces() { while next == " " || next == "\t" { index += 1 } }

    private mutating func skipLine() { while let next, next != "\n" { index += 1 } }

    /// Passes over spaces, line ends and comments.
    private mutating func skipBlank() {
        while let next {
            if next == "#" {
                skipLine()
            } else if next == " " || next == "\t" || next == "\n" {
                index += 1
            } else {
                return
            }
        }
    }
}
