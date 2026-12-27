import Foundation

/// Only complete, first-person statements and concrete project or site conventions
/// are candidates. An assistant's suggestion needs the person's explicit confirmation.
public enum MemoryExtractor {
    public struct Candidate: Sendable, Equatable {
        public let text: String
        public let kind: MemoryBlockMetadata.Kind
        public let host: String?
    }

    // MARK: - Static Variables

    private static let split = try! NSRegularExpression(pattern: #"(?<=[.!?])\s+|[\r\n]+"#)
    private static let optOut = try! NSRegularExpression(
        pattern:
            #"(?i)\b(?:do not|don['’]t|never) (?:remember|save|store|memorize|record) (?:this|that|any|what|my|the|it)\b"#
    )
    private static let noise = try! NSRegularExpression(
        pattern:
            #"(?i)\b(?:today|tonight|tomorrow|yesterday|right now|currently|this (?:time|once|morning|week|turn|chat|request)"#
            + #"|for now|temporarily|just for|broken|errors?|failed|exception|traceback|stack trace|debug|logs?|redacted"#
            + #"|passwords?|passphrases?|passcodes?|secrets?|tokens?|credentials?|api[ _-]?key|private key|bearer"#
            + #"|otp|2fa|verification code|pin code|bank account|routing number|recovery phrase|seed phrase"#
            + #"|never mind|never heard|always happy|always glad|i prefer (?:it|this|that|the other one)"#
            + #"|do not remember|don't remember|do not save|don't save)\b|(?:\d[ -]?){6,}|[A-Za-z0-9_+/=-]{28,}|[<>{}`]"#
    )
    private static let site = try! NSRegularExpression(
        pattern: #"(?i)^(?:on|at) ((?:[a-z0-9-]+\.)+[a-z]{2,}),? (?:we |i )?(?:always |usually )?"#
            + #"(?:use|open|choose|select|go to|find|click|export|download) .+"#)
    private static let statements: [(NSRegularExpression, MemoryBlockMetadata.Kind)] = [
        (#"^(?:always |never |do not use |don't use |no,? use .+ instead of )\S.+"#, MemoryBlockMetadata.Kind.rule),
        (
            #"^(?:i (?:prefer|like to|always use|usually use|work with|use)|my (?:preferred|usual|default) \w+ is) .+"#,
            MemoryBlockMetadata.Kind.preference
        ),
        (
            #"^(?:i(?:'m| am) on (?:a |an )?(?:mac(?:os|book)?|ios|ipad|iphone|windows|android|linux|ubuntu|fedora"#
                + #"|debian|arch linux)|my (?:mac\w*|setup|workflow|machine|editor|laptop) (?:is|uses|runs|includes|consists of))\b.*"#,
            MemoryBlockMetadata.Kind.fact
        ),
        (
            #"^(?:(?:in|for) (?:this|our|the) (?:project|repo(?:sitory)?|codebase),? )?(?:we (?:always |usually )?"#
                + #"(?:use|run|write|keep|name|store|build|deploy|test)|(?:this|our|the|my) (?:project|repo(?:sitory)?|codebase"#
                + #"|team|app|workflow) (?:uses|runs|stores|builds|requires|targets|is|lives)|(?:we|i) (?:decided|agreed)"#
                + #" (?:on|to)|every (?:day|week|morning|monday|friday) i) .+"#,
            MemoryBlockMetadata.Kind.convention
        ),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: .caseInsensitive), $0.1) }

    // MARK: - Actions

    public static func extract(user: String, previousReply: String? = nil) -> [Candidate] {
        guard user.utf8.prefix(8193).count <= 8192 else { return [] }
        var input = user.trimmingCharacters(in: .whitespacesAndNewlines)
        var confirming = false
        if let previousReply,
            ["yes, remember that", "yes, that's our convention", "that's correct, remember it"]
                .contains(input.lowercased().trimmingCharacters(in: .punctuationCharacters)),
            previousReply.utf8.count <= 320, !previousReply.contains("\n")
        {
            confirming = true
            input = previousReply
        }
        guard !input.isEmpty, !input.contains("```"), !input.contains("~~~"),
            !input.contains("\n>"), !input.hasPrefix(">"), !input.hasPrefix("/"),
            optOut.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)) == nil,
            MemoryRiskScanner.scrubSecrets(input).scrubbed == input
        else { return [] }
        let lines = split.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: "\n")
        if confirming, lines.contains("\n") { return [] }
        var result: [Candidate] = []
        for line in lines.split(separator: "\n").prefix(16) {
            var text = line.trimmingCharacters(in: .whitespaces)
            guard text.utf8.count <= 320, !text.contains("?") else { continue }
            for prefix in ["please remember that ", "remember that ", "please remember ", "remember ", "please "]
            where text.lowercased().hasPrefix(prefix) {
                text.removeFirst(prefix.count)
                break
            }
            let folded = text.replacingOccurrences(of: "’", with: "'")
            if confirming,
                !["we ", "this ", "the ", "our ", "on ", "at "].contains(where: folded.lowercased().hasPrefix)
            {
                continue
            }
            let range = NSRange(folded.startIndex..., in: folded)
            guard noise.firstMatch(in: folded, range: range) == nil else { continue }
            if let match = site.firstMatch(in: folded, range: range), let domain = Range(match.range(at: 1), in: folded)
            {
                result.append(Candidate(text: text, kind: .playbook, host: folded[domain].lowercased()))
            } else if let match = statements.first(where: { $0.0.firstMatch(in: folded, range: range) != nil }) {
                result.append(Candidate(text: text, kind: match.1, host: nil))
            }
            if result.count == 4 { break }
        }
        return result
    }

    static func key(_ text: String) -> String {
        let normalized = text.precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
        return MemoryVault.sha256Hex(Data(normalized.utf8))
    }
}
