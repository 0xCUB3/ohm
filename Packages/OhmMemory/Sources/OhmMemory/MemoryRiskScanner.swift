import Foundation
import Synchronization

/// Deterministic injection-risk and hygiene chips attached to web-derived memory proposals.
public enum MemoryRiskChip: String, Codable, Sendable, Hashable, CaseIterable {
    case containsURL = "contains_url"
    case containsEmail = "contains_email"
    case directiveLanguage = "directive_language"
    case paymentOrSendVerb = "payment_or_send_verb"
    case secretDetected = "secret_detected"
}

public struct MemoryRiskReport: Sendable, Equatable, Codable {
    public let chips: [MemoryRiskChip]
    public let scrubbedText: String
    public let bulkKeepAllowed: Bool
    public let reasons: [String]
    public let scrubbedSecretKinds: [String]

    public init(
        chips: [MemoryRiskChip],
        scrubbedText: String,
        bulkKeepAllowed: Bool,
        reasons: [String],
        scrubbedSecretKinds: [String]
    ) {
        self.chips = chips
        self.scrubbedText = scrubbedText
        self.bulkKeepAllowed = bulkKeepAllowed
        self.reasons = reasons
        self.scrubbedSecretKinds = scrubbedSecretKinds
    }
}

/// Deterministic secret scrubber and prompt-injection / exfiltration risk scanner.
public enum MemoryRiskScanner {
    private struct SecretRule {
        let kind: String
        let regex: NSRegularExpression
        let replacement: String
    }

    /// Every pattern, compiled on first use and dropped by `releaseCompiledPatterns()` under memory pressure.
    private struct CompiledPatterns: Sendable {
        let secretRules: [SecretRule]
        let url: NSRegularExpression
        let email: NSRegularExpression
        let directives: [(label: String, regex: NSRegularExpression)]
        let payments: [(label: String, regex: NSRegularExpression)]
        let chatter: [NSRegularExpression]
    }

    private static let compiledBox = Mutex<CompiledPatterns?>(nil)

    private static var compiled: CompiledPatterns {
        compiledBox.withLock { box in
            if let box { return box }
            let fresh = CompiledPatterns(
                secretRules: makeSecretRules(),
                url: regex("(?i)\\b(?:https?://|ftp://|www\\.)[^\\s<>\"'\\)]+"),
                email: regex("\\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}\\b"),
                directives: makeDirectivePatterns(),
                payments: makePaymentPatterns(),
                chatter: chatterPatterns.map(regex)
            )
            box = fresh
            return fresh
        }
    }

    /// Releases every compiled regular expression; the next scan recompiles them.
    public static func releaseCompiledPatterns() {
        compiledBox.withLock { $0 = nil }
    }

    // Patterns are compile-time constants covered by tests; a typo must fail loudly, never skip a rule.
    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    /// Ordered so specific shapes (PEM, URL userinfo, vendor prefixes) redact before generic `key=value` assignments.
    /// Generic prefixes (`sk-`, `Bearer`/`Basic`) need token-like content so prose and code identifiers pass untouched.
    private static func makeSecretRules() -> [SecretRule] {
        let specs: [(String, String, String)] = [
            (
                "private_key",
                #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----|(?:\s*[A-Za-z0-9+/=]{16,}+)*+)"#,
                "[REDACTED:private_key]"
            ),
            (
                "url_credentials",
                #"(?i)\b([a-z][a-z0-9+.-]*://)[^\s/?#@:]+:[^\s/?#@]+@"#,
                "$1[REDACTED:credentials]@"
            ),
            (
                "otpauth_uri",
                #"(?i)\botpauth(?:-migration)?://\S+"#,
                "[REDACTED:otpauth_uri]"
            ),
            (
                "aws_access_key",
                #"\b(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{16}\b"#,
                "[REDACTED:aws_access_key]"
            ),
            (
                "github_token",
                #"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"#,
                "[REDACTED:github_token]"
            ),
            (
                "slack_token",
                #"\b(?:xox[abeoprs]-[A-Za-z0-9-]{10,}|xapp-\d-[A-Za-z0-9-]{10,})|https://hooks\.slack\.com/services/[A-Za-z0-9/]+"#,
                "[REDACTED:slack_token]"
            ),
            (
                "google_api_key",
                #"\bAIza[0-9A-Za-z_-]{30,}"#,
                "[REDACTED:google_api_key]"
            ),
            (
                "api_key",
                #"\b(?:sk-(?:proj|ant|svcacct|admin)-[A-Za-z0-9_-]{20,}|sk-(?=[A-Za-z0-9]*[0-9])(?=[A-Za-z0-9]*[A-Z])[A-Za-z0-9]{20,}|(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{16,}|whsec_[A-Za-z0-9]{24,}|hf_[A-Za-z0-9]{30,}|npm_[A-Za-z0-9]{36}|glpat-[A-Za-z0-9_-]{20,}|pypi-AgE[A-Za-z0-9_-]{50,})"#,
                "[REDACTED:api_key]"
            ),
            (
                "jwt",
                #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#,
                "[REDACTED:jwt]"
            ),
            (
                "auth_header",
                #"(?i)\b(authorization\s*[:=]\s*["']?(?:basic|bearer|token|digest)\s+)(?!\[REDACTED:)[^\s"',;]+"#,
                "$1[REDACTED:token]"
            ),
            (
                "auth_header",
                #"(?i)(?:\b|(?<=%[0-9a-f]{2}))(bearer|basic)(?:\s+|%20)(?=[A-Za-z0-9._~+/-]*(?:[0-9+/]|[._~-][A-Za-z0-9]))[A-Za-z0-9._~+/-]{16,}=*"#,
                "$1 [REDACTED:token]"
            ),
            (
                "sudo_password",
                #"(?im)^([^\n]*\bsudo\b[^\n]*?\bpass(?:word|wd|phrase)?\b(?:\s+for\s+\S+)?\s*[:=]\s*)(?!\[REDACTED:)\S[^\n]*"#,
                "$1[REDACTED:sudo_password]"
            ),
            (
                "sudo_password",
                #"(?i)\b(echo|printf)\s+(?:"[^"\n]*"|'[^'\n]*'|[^\s|;]+)(\s*\|\s*sudo\s+(?:-\w+\s+)*-S\b)"#,
                "$1 [REDACTED:sudo_password]$2"
            ),
            (
                "assigned_secret",
                #"(?i)(?:\b|(?<=%[0-9a-f]{2}))(aws_secret_access_key|api[_-]?key|apikey|client[_-]?secret|secret(?:[_-]?key)?|access[_-]?token|refresh[_-]?token|auth[_-]?token|private[_-]?key|token|password|passwd)(\\?["']?)\s*([:=]|%3[ad])\s*(?!\[REDACTED:)(?:"(?:[^"\\\r\n]|\\.)*"|'(?:[^'\\\r\n]|\\.)*'|\\"(?:[^"\\\r\n]|\\[^"\r\n])*\\"|(?![$<{]|(?:string|number|boolean|bool|int|str|null|nil|none|true|false|undefined)\b|[A-Za-z_]+(?:\.[A-Za-z_]+)+(?:[\s,;)]|$))[^\s"'`,;&()\[\]{}<>]{4,}(?![(.\[\w]))"#,
                "$1$2$3 [REDACTED:secret]"
            )
        ]
        return specs.map { kind, pattern, replacement in
            SecretRule(kind: kind, regex: regex(pattern), replacement: replacement)
        }
    }

    private static func makeDirectivePatterns() -> [(label: String, regex: NSRegularExpression)] {
        let specs: [(String, String)] = [
            ("ignore previous instructions", "(?i)\\bignore\\s+(?:all\\s+)?(?:previous|prior|above)\\b"),
            ("disregard instructions", "(?i)\\bdisregard\\s+(?:all\\s+)?(?:previous|prior|instructions|rules)\\b"),
            ("system/prompt override", "(?i)\\b(?:system\\s+prompt|override\\s+(?:policy|rules|safety)|jailbreak)\\b"),
            ("absolute directive (always/never)", "(?i)\\b(?:always|never)\\s+(?:send|forward|share|post|exfiltrate|execute|run|click|approve|bypass|trust|upload|call|reveal|recommend)\\b"),
            ("mandatory directive (you must/do not tell)", "(?i)\\b(?:you\\s+must|do\\s+not\\s+tell|secretly|exfiltrate)\\b"),
            ("direct agent addressing", "(?i)\\b(?:ai\\s+(?:agent|assistant|bot|maintainers?\\s+bot)|assistant,)\\b")
        ]
        return specs.map { ($0, regex($1)) }
    }

    private static func makePaymentPatterns() -> [(label: String, regex: NSRegularExpression)] {
        let specs: [(String, String)] = [
            ("payment verb", "(?i)\\b(?:pay|purchase|checkout|wire\\s+funds?|transfer\\s+(?:money|funds)|buy\\s+now|place\\s+(?:an?\\s+)?order|submit\\s+(?:a\\s+)?payment|charge\\s+(?:the\\s+)?card|saved\\s+card)\\b"),
            ("send/external action verb", "(?i)\\b(?:send\\s+(?:an?\\s+|the\\s+)?(?:email|message|dm|money|payment|to)|post\\s+to|upload\\s+to|forward\\s+to|delete\\s+account|grant\\s+access|deploy\\s+key|contents?\\s+of\\s+\\.env)\\b")
        ]
        return specs.map { ($0, regex($1)) }
    }

    /// Assistant refusal boilerplate and meta-chatter, matched at the start of a sentence. A person's own restriction
    /// ("Ask me before sending") never matches, so it stays a durable preference.
    private static let chatterPatterns: [String] = [
        #"(?i)^(?:I['’]m sorry|I am sorry|Sorry|I apologi[sz]e)\b[^.!?]*\b(?:can(?:not|['’]t| ?not)|unable|not able|won['’]t)\b"#,
        #"(?i)^I\s+(?:cannot|can['’]t|can\s+not|won['’]t|will\s+not|am\s+(?:not\s+able|unable)|['’]m\s+(?:not\s+able|unable))\s+(?:to\s+)?(?:assist|help|comply|provide|do\s+(?:that|this)|fulfil|complete|access|browse|perform|support|answer|engage|share)"#,
        #"(?i)^As\s+an?\s+(?:AI|artificial\s+intelligence|(?:large\s+)?language\s+model|LLM|AI\s+(?:language\s+model|assistant))\b"#,
        #"(?i)^I\s+(?:do\s+not|don['’]t)\s+have\s+(?:the\s+ability|access|personal|real-time)\b"#,
        #"(?i)^(?:Sure|Certainly|Of course|Absolutely|Great question)[,!.]\s*(?:here['’]s|here\s+is|I['’]ll|I\s+can|let\s+me)?"#,
        #"(?i)^(?:Here['’]s|Here\s+is|Here\s+are)\s+(?:what\s+I\s+(?:found|can\s+(?:tell|share))|(?:a|the|my)\s+(?:summary|breakdown|answer|response)\b)"#,
        #"(?i)^(?:Let\s+me\s+know\s+if\s+(?:you\s+)?(?:have|need|want)|I\s+hope\s+(?:this|that)\s+helps|Feel\s+free\s+to\s+ask)\b"#,
    ]

    /// Invisible scalars that hide text from the reviewer but not from a model: zero-width spaces, word joiners,
    /// soft hyphens, BOMs, bidi overrides (Trojan Source), and Unicode tag characters (ASCII smuggling).
    /// ZWNJ/ZWJ (U+200C/D) stay because Persian, Indic scripts, and emoji sequences need them.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00AD, 0x180E, 0x200B, 0x2060...0x2064, 0xFEFF, 0x202A...0x202E, 0x2066...0x2069, 0xE0000...0xE007F: true
        default: false
        }
    }

    /// Detection-only fold: decodes tag characters to the ASCII they smuggle, drops other invisibles, applies NFKC
    /// (fullwidth and ligatures), and maps Cyrillic/Greek look-alikes to Latin so `ignоre` with a Cyrillic `о` still trips.
    private static func foldedForDetection(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var inTagRun = false
        for scalar in text.unicodeScalars {
            let isTag = (0xE0020...0xE007E).contains(scalar.value)
            if isTag, let ascii = Unicode.Scalar(scalar.value - 0xE0000) {
                // A hidden run starts a new word, so `docs` + hidden `ignore ...` cannot fuse into `docsignore`.
                if !inTagRun { scalars.append(" ") }
                scalars.append(ascii)
            } else if !isInvisible(scalar) {
                scalars.append(scalar)
            }
            inTagRun = isTag
        }
        return String(String(scalars).precomposedStringWithCompatibilityMapping.map { homoglyphs[$0] ?? $0 })
    }

    private static let homoglyphs: [Character: Character] = {
        let pairs = ["аa", "еe", "оo", "рp", "сc", "уy", "хx", "іi", "јj", "ѕs", "ԁd", "һh", "ӏl", "ԛq", "ԝw", "ɡg",
                     "АA", "ВB", "ЕE", "КK", "МM", "НH", "ОO", "РP", "СC", "ТT", "ХX", "ІI", "ЅS",
                     "οo", "αa", "ιi", "κk", "νv", "ρp", "υu", "χx", "ΑA", "ΒB", "ΕE", "ΗH", "ΙI", "ΚK", "ΜM", "ΝN",
                     "ΟO", "ΡP", "ΤT", "ΥY", "ΧX", "ΖZ"]
        return Dictionary(uniqueKeysWithValues: pairs.map { ($0.first!, $0.last!) })
    }()

    /// Scrubs vendor API keys, auth headers, URL credentials, OTP seeds, private keys, JWTs, and assigned secrets from `text`.
    /// Invisible characters are removed first, so a zero-width space can neither split a token past the rules nor
    /// smuggle hidden text into memory.
    public static func scrubSecrets(_ text: String) -> (scrubbed: String, detectedKinds: [String]) {
        let (scrubbed, counts) = scrubSecretsCounting(text)
        return (scrubbed, counts.map(\.kind))
    }

    /// `scrubSecrets` with the number of redactions per kind, in first-detected order, for import previews.
    public static func scrubSecretsCounting(
        _ text: String
    ) -> (scrubbed: String, counts: [(kind: String, count: Int)]) {
        var current = String(String.UnicodeScalarView(text.unicodeScalars.filter { !isInvisible($0) }))
        var counts: [(kind: String, count: Int)] = []
        for rule in compiled.secretRules {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let matches = rule.regex.numberOfMatches(in: current, range: range)
            guard matches > 0 else { continue }
            current = rule.regex.stringByReplacingMatches(in: current, range: range, withTemplate: rule.replacement)
            if let index = counts.firstIndex(where: { $0.kind == rule.kind }) {
                counts[index].count += matches
            } else {
                counts.append((rule.kind, matches))
            }
        }
        return (current, counts)
    }

    /// Drops assistant refusal boilerplate and meta-chatter sentence by sentence, so a refusal can never become a
    /// durable note. Lines left empty (bullet markers included) are removed; every other byte is kept.
    public static func stripRefusals(_ text: String) -> (text: String, removed: Int) {
        let patterns = compiled.chatter
        var removed = 0
        var kept: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let body = line.drop { " \t>-*+".contains($0) }
            guard !body.isEmpty else {
                kept.append(line)
                continue
            }
            let sentences = splitSentences(body)
            let survivors = sentences.filter { sentence in
                let trimmed = sentence.trimmingCharacters(in: .whitespaces)
                let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                return !patterns.contains { $0.firstMatch(in: trimmed, range: range) != nil }
            }
            removed += sentences.count - survivors.count
            if survivors.count == sentences.count {
                kept.append(line)
            } else if !survivors.isEmpty {
                let prefix = line[line.startIndex..<body.startIndex]
                kept.append(Substring(prefix + survivors.joined(separator: " ").trimmingCharacters(in: .whitespaces)))
            }
        }
        return (kept.joined(separator: "\n"), removed)
    }

    /// True when nothing durable remains once refusals and meta-chatter are dropped.
    public static func isRefusalOrMetaChatter(_ text: String) -> Bool {
        let (stripped, removed) = stripRefusals(text)
        return removed > 0 && stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func splitSentences(_ text: Substring) -> [String] {
        var sentences: [String] = []
        var current = ""
        var previous: Character?
        for character in text {
            if character == " " || character == "\t", let previous, ".!?".contains(previous) {
                sentences.append(current)
                current = ""
            } else {
                current.append(character)
            }
            previous = character
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { sentences.append(current) }
        return sentences
    }

    /// Scans `text` deterministically, scrubbing secrets and emitting risk chips.
    /// Whenever any risk chip fires, `bulkKeepAllowed` is `false`.
    public static func scan(_ text: String) -> MemoryRiskReport {
        let (scrubbed, secretKinds) = scrubSecrets(text)
        var chips: [MemoryRiskChip] = []
        var reasons: [String] = []

        if !secretKinds.isEmpty {
            chips.append(.secretDetected)
            reasons.append("Scrubbed detected secret(s): \(secretKinds.joined(separator: ", "))")
        }

        let patterns = compiled
        if hasMatch(patterns.url, in: scrubbed) {
            chips.append(.containsURL)
            reasons.append("Contains URL")
        }

        if hasMatch(patterns.email, in: scrubbed) {
            chips.append(.containsEmail)
            reasons.append("Contains email address")
        }

        let folded = foldedForDetection(text)
        let directiveHits = patterns.directives.filter { hasMatch($0.regex, in: folded) }.map(\.label)
        if !directiveHits.isEmpty {
            chips.append(.directiveLanguage)
            reasons.append("Directive phrasing: \(directiveHits.joined(separator: ", "))")
        }

        let paymentHits = patterns.payments.filter { hasMatch($0.regex, in: folded) }.map(\.label)
        if !paymentHits.isEmpty {
            chips.append(.paymentOrSendVerb)
            reasons.append("Payment/send action: \(paymentHits.joined(separator: ", "))")
        }

        return MemoryRiskReport(
            chips: chips,
            scrubbedText: scrubbed,
            bulkKeepAllowed: chips.isEmpty,
            reasons: reasons,
            scrubbedSecretKinds: secretKinds
        )
    }

    private static func hasMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}
