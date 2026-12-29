import Foundation

/// Decodes the CSV files that Apple Passwords, browsers and password managers export into the batch an
/// import plans with. It holds an RFC 4180 reader and what the columns of those files are called.
public enum VaultCSVImporter {
    // MARK: - Static Variables

    /// The largest file taken, in bytes. A password export is far smaller, and all of it is held in memory.
    public static let maximumBytes = 25 * 1024 * 1024

    // MARK: - Types

    /// Why a file has no passwords to offer. It names a row at most, never what the row holds.
    public enum Failure: Error, Equatable, LocalizedError {
        case unreadable
        case tooLarge
        case missingColumns
        case damagedRow(Int)

        public var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "Ohm couldn’t read this file.")
            case .tooLarge: String(localized: "This file is too large to be a password export.")
            case .missingColumns: String(localized: "This file has no website and password columns.")
            case .damagedRow(let row):
                String(localized: "Row \(row) of this file is damaged. Export your passwords again, then try again.")
            }
        }
    }

    /// Where a file keeps each part of a login. A part may have several columns, the preferred one first.
    private struct Columns {
        // MARK: - Static Variables

        /// Websites columns that hold several addresses in one cell, separated by commas or line breaks.
        private static let websiteLists: Set<String> = ["urls", "login_uri"]

        // MARK: - Variables

        private let title: [Int]
        private let website: [Int]
        private let username: [Int]
        private let password: [Int]
        private let notes: [Int]
        private let code: [Int]
        private let listsWebsites: Bool
        private let count: Int

        // MARK: - Initializers

        /// Nil when `header` doesn't name both a website and a password column.
        init?(_ header: [String]) {
            let names = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            func columns(_ known: String...) -> [Int] {
                known.flatMap { name in names.indices.filter { names[$0] == name } }
            }
            title = columns("title", "name", "item name")
            website = columns("url", "urls", "origin", "website", "login_uri", "hostname")
            username = columns("username", "user", "login_username", "email")
            password = columns("password", "login_password")
            notes = columns("notes", "note", "extra", "comments")
            code = columns("otpauth", "totp", "login_totp", "otp")
            guard let site = website.first, !password.isEmpty else { return nil }
            listsWebsites = Self.websiteLists.contains(names[site])
            count = names.count
        }

        // MARK: - Actions - Decoding

        /// Whether `row` has values past the last column, as when a comma in a password wasn't quoted. Its
        /// values can't be told apart then.
        func overflows(_ row: [String]) -> Bool { row.dropFirst(count).contains { !$0.isEmpty } }

        func item(from row: [String]) -> CXFImportedItem {
            let title = text(title, in: row)
            let username = text(username, in: row)
            let password = value(password, in: row)
            let notes = text(notes, in: row)
            let codeText = text(code, in: row)
            let code = Self.configuration(codeText, title: title, username: username)
            let sites = OhmVaultCXFImporter.websites(
                from: addresses(in: text(website, in: row)).compactMap(Self.url))

            var omissions: Set<CXFOmission> = []
            var logins: [CXFImportedLogin] = []
            if !codeText.isEmpty, code == nil { omissions.insert(.unsupportedCode) }
            if password.isEmpty, code == nil {
                if omissions.isEmpty { omissions.insert(notes.isEmpty ? .noPassword : .noteOnly) }
            } else if sites.isEmpty {
                omissions.insert(.noWebsite)
            } else {
                logins.append(
                    CXFImportedLogin(
                        title: title, origins: sites, username: username, password: password.isEmpty ? nil : password,
                        totp: code, notes: notes.isEmpty ? nil : notes))
            }
            let names = [title, sites.first.flatMap { URL(string: $0)?.host() } ?? "", username]
            return CXFImportedItem(
                title: names.first { !$0.isEmpty } ?? "", logins: logins, omissions: omissions.sorted())
        }

        /// The first of `columns` that `row` fills in, exactly as written: a password may start or end with
        /// a space.
        private func value(_ columns: [Int], in row: [String]) -> String {
            columns.lazy.filter(row.indices.contains).map { row[$0] }.first { !$0.isEmpty } ?? ""
        }

        private func text(_ columns: [Int], in row: [String]) -> String {
            value(columns, in: row).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private func addresses(in cell: String) -> [String] {
            guard listsWebsites else { return [cell] }
            return cell.split(whereSeparator: \.isNewline).flatMap { line in
                var found: [String] = []
                for part in line.split(separator: ",") {
                    let address = part.trimmingCharacters(in: .whitespaces)
                    // A comma can belong to a path. What follows it there is no website of its own, and
                    // taking it for one would offer the password to a stranger.
                    if !address.contains("://"), let last = found.last, Self.hasPath(last) { continue }
                    found.append(address)
                }
                return found
            }
        }

        private static func hasPath(_ address: String) -> Bool {
            let rest = address.range(of: "://").map { address[$0.upperBound...] } ?? address[...]
            return rest.firstIndex { "/?#".contains($0) }.map { rest[$0...].count > 1 } ?? false
        }

        /// The address as a URL. One that starts with an IP address and a port only parses with a scheme.
        private static func url(_ address: String) -> URL? {
            guard !address.isEmpty, !address.contains(where: \.isWhitespace) else { return nil }
            return URL(string: address) ?? (address.contains("://") ? nil : URL(string: "https://\(address)"))
        }

        /// The code that `text` sets up, which is an `otpauth` link or only its secret.
        private static func configuration(_ text: String, title: String, username: String) -> VaultTOTPConfiguration? {
            if text.contains("://") { return VaultTOTPConfiguration(otpauthURI: text) }
            return VaultTOTPConfiguration.decodeBase32(text).flatMap {
                try? VaultTOTPConfiguration(
                    secret: $0, issuer: title.isEmpty ? nil : title, accountName: username.isEmpty ? nil : username)
            }
        }
    }

    // MARK: - Actions - Decoding

    /// The items in `data`, one for every row that isn't empty. `name` is the file's, for the report.
    public static func decode(_ data: Data, named name: String) throws(Failure) -> CXFImportBatch {
        guard data.count <= maximumBytes else { throw .tooLarge }
        guard String(data: data, encoding: .utf8) != nil else { throw .unreadable }
        let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]
        let rows = try rows(in: Array(data.starts(with: byteOrderMark) ? data.dropFirst(byteOrderMark.count) : data))

        guard let first = rows.firstIndex(where: { !isEmpty($0) }), let columns = Columns(rows[first]) else {
            throw .missingColumns
        }
        var items: [CXFImportedItem] = []
        for (index, row) in rows.enumerated().dropFirst(first + 1) where !isEmpty(row) {
            guard !columns.overflows(row) else { throw .damagedRow(index + 1) }
            items.append(columns.item(from: row))
        }
        return CXFImportBatch(exporterDisplayName: name, items: items)
    }

    private static func isEmpty(_ row: [String]) -> Bool { row.allSatisfy { $0.allSatisfy(\.isWhitespace) } }

    // MARK: - Actions - Reading

    /// Splits UTF-8 text into rows of cells as RFC 4180 describes, with any line ending. Empty lines are
    /// kept, so a row's place is its number in a spreadsheet.
    private static func rows(in bytes: [UInt8]) throws(Failure) -> [[String]] {
        let quote = UInt8(ascii: "\"")
        var rows: [[String]] = []
        var row: [String] = []
        var cell: [UInt8] = []
        var isQuoted = false
        var index = 0

        func endCell() {
            row.append(String(decoding: cell, as: UTF8.self))
            cell.removeAll(keepingCapacity: true)
        }
        func endRow() {
            endCell()
            rows.append(row)
            row = []
        }

        while index < bytes.count {
            let byte = bytes[index]
            let next = index + 1 < bytes.count ? bytes[index + 1] : nil
            index += 1
            switch byte {
            case quote where isQuoted && next == quote:
                cell.append(quote)
                index += 1
            case quote where isQuoted: isQuoted = false
            case _ where isQuoted: cell.append(byte)
            case quote where cell.isEmpty: isQuoted = true
            case UInt8(ascii: ","): endCell()
            case UInt8(ascii: "\n"): endRow()
            case UInt8(ascii: "\r"):
                if next == UInt8(ascii: "\n") { index += 1 }
                endRow()
            default: cell.append(byte)
            }
        }
        // A quote that never closes has swallowed every row after it.
        guard !isQuoted else { throw .damagedRow(rows.count + 1) }
        if !row.isEmpty || !cell.isEmpty { endRow() }
        return rows
    }
}
