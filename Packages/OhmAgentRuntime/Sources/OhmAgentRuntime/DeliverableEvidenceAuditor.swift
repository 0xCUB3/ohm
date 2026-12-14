import Foundation

// MARK: - Types

/// How much an audit issue matters: a blocking issue fails the audit, so the agent fixes it before finishing.
public struct DeliverableAuditSeverity: Sendable, Codable, Hashable {
    public static let error = DeliverableAuditSeverity(name: "error", blocksFinish: true)
    public static let warning = DeliverableAuditSeverity(name: "warning", blocksFinish: false)

    public let name: String
    public let blocksFinish: Bool
}

/// One kind of deliverable defect, carrying the severity it is reported with.
public struct DeliverableAuditCheck: Sendable, Codable, Hashable {
    /// Mid-fetch text such as "history not retrieved" or "TBD" left in a deliverable.
    public static let unfinishedPlaceholder = DeliverableAuditCheck(name: "unfinished-placeholder", severity: .error)
    /// Raw HTML tags or entities (`<span>`, `&nbsp;`) scraped into CSV cells.
    public static let htmlJunk = DeliverableAuditCheck(name: "html-junk", severity: .error)
    public static let duplicateRow = DeliverableAuditCheck(name: "duplicate-row", severity: .error)
    public static let duplicateKey = DeliverableAuditCheck(name: "duplicate-key", severity: .error)
    public static let missingKeyColumn = DeliverableAuditCheck(name: "missing-key-column", severity: .error)
    public static let raggedRow = DeliverableAuditCheck(name: "ragged-row", severity: .error)
    public static let emptyCells = DeliverableAuditCheck(name: "empty-cells", severity: .warning)
    /// A Markdown summary claims a row count (e.g. "40 offers") the matching CSV doesn't have.
    public static let countMismatch = DeliverableAuditCheck(name: "count-mismatch", severity: .error)
    public static let unreadable = DeliverableAuditCheck(name: "unreadable", severity: .error)

    public let name: String
    public let severity: DeliverableAuditSeverity
}

public struct DeliverableAuditIssue: Sendable, Codable, Hashable {
    public let check: DeliverableAuditCheck
    public let severity: DeliverableAuditSeverity
    /// Path relative to the audited directory.
    public let file: String
    public let message: String

    public init(check: DeliverableAuditCheck, file: String, message: String) {
        self.check = check
        self.severity = check.severity
        self.file = file
        self.message = message
    }
}

public struct DeliverableAuditReport: Sendable, Codable, Hashable {
    public let filesScanned: [String]
    public let issues: [DeliverableAuditIssue]

    /// False when any issue blocks finishing; warnings alone still pass.
    public var passed: Bool { !issues.contains { $0.severity.blocksFinish } }

    /// Plain-text verdict an agent can read before it declares the task done.
    public var formattedSummary: String {
        let errors = issues.filter { $0.severity.blocksFinish }.count
        let warnings = issues.count - errors
        let files = "\(filesScanned.count) file\(filesScanned.count == 1 ? "" : "s")"
        guard !issues.isEmpty else { return "Deliverable audit passed: \(files), no issues." }
        let verdict = passed ? "passed with warnings" : "failed"
        var lines = ["Deliverable audit \(verdict): \(errors) error\(errors == 1 ? "" : "s"), \(warnings) warning\(warnings == 1 ? "" : "s") in \(files)."]
        lines += issues.map { "- [\($0.severity.name)] \($0.file): \($0.message)" }
        return lines.joined(separator: "\n")
    }

    public init(filesScanned: [String], issues: [DeliverableAuditIssue]) {
        self.filesScanned = filesScanned
        self.issues = issues
    }
}

/// Deterministic pre-finish reconciliation of a deliverable directory's `.csv`, `.md` and `.json` files: catches
/// unfinished fetch placeholders, scraped HTML in cells, duplicate rows and keys, and summary counts that disagree
/// with the CSV they describe. Pure text work, no network or model.
public struct DeliverableEvidenceAuditor: Sendable, Codable {
    // MARK: - Types

    private struct CSVFile {
        let path: String
        let headNoun: String
        let rowCount: Int
    }

    // MARK: - Static Variables

    static let auditedExtensions: Set<String> = ["csv", "md", "json"]

    private static let placeholderPattern = regex(
        #"(?i:\b(?:history not retrieved|not yet fetched|pending fetch|placeholders?)\b)|\b(?:TBD|TODO)\b"#
    )
    private static let htmlJunkPattern = regex(
        #"</?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?/?>|&(?:nbsp|amp|lt|gt|quot|apos|#[0-9]+|#x[0-9A-Fa-f]+);"#
    )
    /// A count followed by up to three words: "40 offers", "104 verified GPU candidates".
    private static let countClaimPattern = regex(#"(?<![\w$.,])(\d{1,3}(?:,\d{3})+|\d+)((?:[ \t]+[A-Za-z][A-Za-z-]*){1,3})"#)
    /// Words that end a counted phrase, so "5 of the offers" isn't read as a claim of 5 offers.
    private static let claimStopWords: Set<String> = [
        "of", "the", "in", "for", "from", "out", "per", "with", "than", "to", "and", "or", "at", "on", "by", "a", "an"
    ]
    /// Nouns that name a CSV's rows without naming the CSV; matched only when the directory has one CSV.
    private static let genericRowNouns: Set<String> = ["row", "record", "entry", "result", "item", "line"]

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    /// Audits every `.csv`, `.md` and `.json` file under `url` (hidden files skipped).
    /// - Parameter keyColumns: composite key columns per CSV, keyed by file name or relative path.
    public func auditDirectory(at url: URL, keyColumns: [String: [String]] = [:]) throws -> DeliverableAuditReport {
        let root = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: root.path])
        }
        let files = deliverableFiles(in: root)
        var issues: [DeliverableAuditIssue] = []
        var csvFiles: [CSVFile] = []
        var markdown: [(path: String, text: String)] = []

        for (path, fileURL) in files {
            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
                issues.append(DeliverableAuditIssue(check: .unreadable, file: path, message: "Not readable as UTF-8 text."))
                continue
            }
            issues += placeholderIssues(in: text, file: path)
            switch fileURL.pathExtension.lowercased() {
            case "csv":
                let keys = keyColumns[path] ?? keyColumns[fileURL.lastPathComponent]
                let (csvIssues, rowCount) = auditCSV(text, file: path, keyColumns: keys)
                issues += csvIssues
                csvFiles.append(CSVFile(path: path, headNoun: Self.headNoun(ofFile: fileURL), rowCount: rowCount))
            case "md":
                markdown.append((path, text))
            default:
                if (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) == nil {
                    issues.append(DeliverableAuditIssue(check: .unreadable, file: path, message: "Invalid JSON."))
                }
            }
        }
        for (path, text) in markdown {
            issues += countMismatchIssues(in: text, file: path, csvFiles: csvFiles)
        }
        return DeliverableAuditReport(filesScanned: files.map(\.path), issues: issues)
    }

    // MARK: - Actions: Files

    private func deliverableFiles(in root: URL) -> [(path: String, url: URL)] {
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )
        var files: [(path: String, url: URL)] = []
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        while let fileURL = enumerator?.nextObject() as? URL {
            guard Self.auditedExtensions.contains(fileURL.pathExtension.lowercased()),
                  (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let full = fileURL.standardizedFileURL.path
            files.append((full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : fileURL.lastPathComponent, fileURL))
        }
        return files.sorted { $0.path < $1.path }
    }

    // MARK: - Actions: Placeholders

    /// One issue per distinct placeholder phrase, naming the first line it appears on.
    private func placeholderIssues(in text: String, file: String) -> [DeliverableAuditIssue] {
        let ns = text as NSString
        var firstLine: [String: Int] = [:]
        var order: [String] = []
        for match in Self.placeholderPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let phrase = ns.substring(with: match.range)
            let key = phrase.lowercased()
            guard firstLine[key] == nil else { continue }
            firstLine[key] = Self.lineNumber(of: match.range.location, in: ns)
            order.append(phrase)
        }
        return order.map { phrase in
            DeliverableAuditIssue(
                check: .unfinishedPlaceholder, file: file,
                message: "Unfinished placeholder \"\(phrase)\" on line \(firstLine[phrase.lowercased()] ?? 0); finish fetching before submitting."
            )
        }
    }

    // MARK: - Actions: CSV

    /// Row-level checks; also returns the data row count for summary reconciliation.
    private func auditCSV(_ text: String, file: String, keyColumns: [String]?) -> ([DeliverableAuditIssue], Int) {
        let records = Self.parseCSV(text)
        guard let header = records.first else { return ([], 0) }
        let rows = Array(records.dropFirst())
        let columnName = { (index: Int) in index < header.count ? header[index].trimmingCharacters(in: .whitespaces) : "#\(index + 1)" }
        var issues: [DeliverableAuditIssue] = []
        func report(_ check: DeliverableAuditCheck, _ message: String) {
            issues.append(DeliverableAuditIssue(check: check, file: file, message: message))
        }

        // Ragged rows. CSV row numbers count the header as row 1.
        let ragged = rows.indices.filter { rows[$0].count != header.count }
        if !ragged.isEmpty {
            let examples = ragged.prefix(3).map { "row \($0 + 2) has \(rows[$0].count)" }.joined(separator: ", ")
            report(.raggedRow, "\(ragged.count) row\(ragged.count == 1 ? "" : "s") don't match the header's \(header.count) columns (\(examples)).")
        }

        // Exact duplicate rows.
        var seenRows: [[String]: Int] = [:]
        var duplicateRows: [(row: Int, original: Int)] = []
        for (index, row) in rows.enumerated() {
            if let original = seenRows[row] {
                duplicateRows.append((index + 2, original + 2))
            } else {
                seenRows[row] = index
            }
        }
        if !duplicateRows.isEmpty {
            let examples = duplicateRows.prefix(3).map { "row \($0.row) repeats row \($0.original)" }.joined(separator: ", ")
            report(.duplicateRow, "\(duplicateRows.count) exact duplicate row\(duplicateRows.count == 1 ? "" : "s") (\(examples)).")
        }

        // Duplicate composite keys among rows that aren't already exact duplicates.
        if let keyColumns, !keyColumns.isEmpty {
            let normalizedHeader = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            let indices = keyColumns.map { normalizedHeader.firstIndex(of: $0.trimmingCharacters(in: .whitespaces).lowercased()) }
            let missing = zip(keyColumns, indices).filter { $0.1 == nil }.map(\.0)
            if !missing.isEmpty {
                report(.missingKeyColumn, "Key column\(missing.count == 1 ? "" : "s") \(missing.map { "'\($0)'" }.joined(separator: ", ")) not in header.")
            } else {
                let keyIndices = indices.compactMap { $0 }
                let duplicateRowNumbers = Set(duplicateRows.map(\.row))
                var seenKeys: [[String]: Int] = [:]
                var duplicateKeys: [(row: Int, original: Int, key: [String])] = []
                for (index, row) in rows.enumerated() where !duplicateRowNumbers.contains(index + 2) {
                    let key = keyIndices.map { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : "" }
                    if let original = seenKeys[key] {
                        duplicateKeys.append((index + 2, original + 2, key))
                    } else {
                        seenKeys[key] = index
                    }
                }
                if !duplicateKeys.isEmpty {
                    let examples = duplicateKeys.prefix(3)
                        .map { "row \($0.row) repeats row \($0.original) (\($0.key.joined(separator: " / ")))" }
                        .joined(separator: ", ")
                    report(.duplicateKey, "\(duplicateKeys.count) duplicate key\(duplicateKeys.count == 1 ? "" : "s") on \(keyColumns.joined(separator: " + ")): \(examples).")
                }
            }
        }

        // HTML junk and empty cells, aggregated per column.
        var junk: [Int: (count: Int, row: Int, cell: String)] = [:]
        var empty: [Int: (count: Int, row: Int)] = [:]
        for (index, row) in rows.enumerated() {
            for (column, cell) in row.enumerated() {
                if cell.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    empty[column] = ((empty[column]?.count ?? 0) + 1, empty[column]?.row ?? index + 2)
                } else if Self.htmlJunkPattern.firstMatch(in: cell, range: NSRange(location: 0, length: (cell as NSString).length)) != nil {
                    junk[column] = ((junk[column]?.count ?? 0) + 1, junk[column]?.row ?? index + 2, junk[column]?.cell ?? cell)
                }
            }
        }
        for column in junk.keys.sorted() {
            let entry = junk[column]!
            let sample = entry.cell.count > 60 ? String(entry.cell.prefix(57)) + "..." : entry.cell
            report(.htmlJunk, "Column '\(columnName(column))' has HTML markup or entities in \(entry.count) row\(entry.count == 1 ? "" : "s") (row \(entry.row): \"\(sample)\").")
        }
        for column in empty.keys.sorted() {
            let entry = empty[column]!
            report(.emptyCells, "Column '\(columnName(column))' is empty in \(entry.count) of \(rows.count) rows (first at row \(entry.row)).")
        }
        return (issues, rows.count)
    }

    // MARK: - Actions: Count reconciliation

    /// For each CSV a summary counts, the summary must state its actual row count at least once.
    private func countMismatchIssues(in text: String, file: String, csvFiles: [CSVFile]) -> [DeliverableAuditIssue] {
        guard !csvFiles.isEmpty else { return [] }
        let ns = text as NSString
        var claims: [String: [Int]] = [:]
        for match in Self.countClaimPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let number = Int(ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")) else { continue }
            for word in ns.substring(with: match.range(at: 2)).split(whereSeparator: \.isWhitespace) {
                let lowered = word.lowercased()
                if Self.claimStopWords.contains(lowered) { break }
                let noun = Self.stem(lowered)
                let matching = csvFiles.filter {
                    $0.headNoun == noun || (csvFiles.count == 1 && Self.genericRowNouns.contains(noun))
                }
                guard !matching.isEmpty else { continue }
                for csv in matching { claims[csv.path, default: []].append(number) }
                break
            }
        }
        return csvFiles.compactMap { csv in
            guard let numbers = claims[csv.path], !numbers.contains(csv.rowCount) else { return nil }
            let stated = numbers.map(String.init).joined(separator: ", ")
            return DeliverableAuditIssue(
                check: .countMismatch, file: file,
                message: "Claims \(stated) \(csv.headNoun)s, but \(csv.path) has \(csv.rowCount) data row\(csv.rowCount == 1 ? "" : "s")."
            )
        }
    }

    // MARK: - Actions: Parsing

    /// RFC 4180 records: quoted fields may hold commas, newlines and doubled quotes; blank lines are skipped.
    static func parseCSV(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var fieldWasQuoted = false
        var characters = Array(text)
        if characters.first == "\u{FEFF}" { characters.removeFirst() }
        func endRecord() {
            record.append(field)
            if record.count > 1 || !record[0].isEmpty || fieldWasQuoted { records.append(record) }
            record = []
            field = ""
            fieldWasQuoted = false
        }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if quoted {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"", field.isEmpty {
                quoted = true
                fieldWasQuoted = true
            } else if character == "," {
                record.append(field)
                field = ""
                fieldWasQuoted = false
            } else if character == "\n" || character == "\r\n" || character == "\r" {
                endRecord()
            } else {
                field.append(character)
            }
            index += 1
        }
        if !field.isEmpty || !record.isEmpty || fieldWasQuoted { endRecord() }
        return records
    }

    /// The last word of a file's stem, singular: `gpu_offers.csv` -> "offer".
    static func headNoun(ofFile url: URL) -> String {
        let words = url.deletingPathExtension().lastPathComponent.lowercased()
            .split { !$0.isLetter }
        return stem(String(words.last ?? ""))
    }

    /// Crude singular form, applied identically to file names and summary words so they compare.
    static func stem(_ word: String) -> String {
        if word.hasSuffix("ies"), word.count > 3 { return String(word.dropLast(3)) + "y" }
        for suffix in ["ches", "shes", "sses", "xes"] where word.hasSuffix(suffix) { return String(word.dropLast(2)) }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), word.count > 1 { return String(word.dropLast()) }
        return word
    }

    private static func lineNumber(of location: Int, in text: NSString) -> Int {
        var line = 1
        var cursor = 0
        while cursor < location {
            let range = text.range(of: "\n", range: NSRange(location: cursor, length: location - cursor))
            guard range.location != NSNotFound else { break }
            line += 1
            cursor = range.location + 1
        }
        return line
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are literals checked by the tests, so a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern)
    }
}
