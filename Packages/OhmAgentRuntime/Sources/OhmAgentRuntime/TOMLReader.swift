import Foundation

/// Reads the tables of a TOML file, such as Codex's `config.toml`. It reads what it can: a line it doesn't understand is
/// passed over, and dates and numbers come back as their text.
struct TOMLReader {
    // MARK: - Types

    indirect enum Value: Equatable {
        case text(String)
        case bool(Bool)
        case array([Value])
        case table([String: Value])

        var text: String? { if case .text(let text) = self { text } else { nil } }
        var bool: Bool? { if case .bool(let bool) = self { bool } else { nil } }
        var array: [Value]? { if case .array(let array) = self { array } else { nil } }
        var table: [String: Value]? { if case .table(let table) = self { table } else { nil } }

        /// Puts `value` at `path`, making the tables on the way. What already stands there stays.
        mutating func set(_ value: Value, at path: ArraySlice<String>) {
            guard let key = path.first else { return }
            guard var table else { return }
            if path.count == 1 {
                if table[key] == nil { table[key] = value }
            } else {
                var child = table[key] ?? .table([:])
                child.set(value, at: path.dropFirst())
                table[key] = child
            }
            self = .table(table)
        }
    }

    private struct Unreadable: Error {}

    // MARK: - Static Variables

    private static let bareKey = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-".unicodeScalars)
    private static let escapes: [Unicode.Scalar: Unicode.Scalar] = [
        "n": "\n", "t": "\t", "r": "\r", "b": "\u{8}", "f": "\u{C}", "e": "\u{1B}", "\"": "\"", "\\": "\\",
    ]
    private static let maxDepth = 32

    // MARK: - Variables

    private let scalars: [Unicode.Scalar]
    private var index = 0
    private var depth = 0

    private var next: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

    // MARK: - Initializers

    private init(_ text: String) { scalars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars) }

    // MARK: - Actions - Reading

    static func read(_ text: String) -> [String: Value] {
        var reader = TOMLReader(text)
        return reader.document()
    }

    private mutating func document() -> [String: Value] {
        var root = Value.table([:])
        /// The table the lines go to, or nil within one of an array of tables, which nothing here needs.
        var table: [String]? = []
        while true {
            skipBlank()
            guard next != nil else { return root.table ?? [:] }
            do {
                if take("[") {
                    let isArray = take("[")
                    table = nil
                    let path = try key()
                    guard take("]"), !isArray || take("]") else { throw Unreadable() }
                    if !isArray {
                        table = path
                        root.set(.table([:]), at: path[...])
                    }
                } else {
                    let path = try key()
                    guard take("=") else { throw Unreadable() }
                    let value = try value()
                    if let table { root.set(value, at: (table + path)[...]) }
                }
                skipSpaces()
                guard next == nil || next == "\n" || next == "#" else { throw Unreadable() }
            } catch {}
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
                while let next, Self.bareKey.contains(next) { index += 1 }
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
                guard take("=") else { throw Unreadable() }
                table.set(try value(), at: path[...])
                skipBlank()
                guard take(",") || next == "}" else { throw Unreadable() }
            }
        }
        let start = index
        while let next, !",]}#\n".unicodeScalars.contains(next) { index += 1 }
        let word = text(from: start).trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { throw Unreadable() }
        return Bool(word).map(Value.bool) ?? .text(word)
    }

    private mutating func string() throws -> String {
        guard let quote = next else { throw Unreadable() }
        let isLong = index + 2 < scalars.count && scalars[index + 1] == quote && scalars[index + 2] == quote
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
