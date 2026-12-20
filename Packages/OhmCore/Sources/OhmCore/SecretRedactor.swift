import Foundation

/// Finds credentials in text a person typed or a page or terminal produced, such as an API token, a bearer header, a
/// private key or a password, and replaces each with `[REDACTED]`, so none reaches disk in plain text. Prose, math,
/// code and addresses that only mention passwords stay as they are.
public enum SecretRedactor {
    // MARK: - Static Variables

    public static let placeholder = "[REDACTED]"

    /// Fixed-shape credentials, replaced whole, or after the prefix a template keeps as `$1`.
    private static let tokenRules: [(NSRegularExpression, String)] = [
        // PEM private keys, whole; a block cut off before its END line loses each whole key line that follows it.
        (
            #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----|(?:(?:\r?\n[ \t]*)+(?:[A-Za-z0-9+/=]{4,}|[A-Za-z-]+:[^\n]*)[ \t]*(?=\r?\n|$))*)"#,
            placeholder
        ),
        // GitHub, OpenAI, Anthropic, Google, Slack and AWS keys.
        (#"\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}"#, placeholder),
        (#"\bsk-(?:ant-|proj-)?(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{20,}"#, placeholder),
        (#"\bAIza[0-9A-Za-z_-]{30,}"#, placeholder),
        (#"\bxox[abposr]-[A-Za-z0-9-]{10,}"#, placeholder),
        (#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, placeholder),
        // Bearer and Basic authorization values.
        (#"\b((?i:Bearer|Basic))[ \t]+(?=[A-Za-z0-9._~+/=-]*[0-9])[A-Za-z0-9._~+/=-]{16,}"#, "$1 \(placeholder)"),
        // A password echoed into `sudo -S`.
        (#"(?i)\becho[ \t]+(?:'[^'\n]*'|"[^"\n]*"|[^\s'"|]+)([ \t]*\|[ \t]*sudo[ \t]+-S)"#, "echo \(placeholder)$1"),
        // TOTP / authenticator setup URIs.
        (#"(?i)\b(?:apple-)?otpauth(?:-migration)?://[^\s"'<>)}\]]+"#, placeholder),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// A password keyword, an optional `for <user>` (as in sudo's prompt), a separator (`:`, `=`, `is`, `was`) and
    /// the value on the same line, up to an address's next `&name=`. `passwordValue(_:keyword:separator:)` decides whether the value is a secret.
    private static let passwordRx = try! NSRegularExpression(
        pattern:
            #"(?i)\b(sudo[ \t]+password|password|passwd|passphrase|passcode|pass|pwd|pw)\b["']?((?:[ \t]+for[ \t]+[^\s:]{1,64})?[ \t]*(?::|=|\bis\b|\bwas\b)[ \t]*)((?:[^\s&]|&(?![A-Za-z_][A-Za-z0-9_]*=))+)"#
    )

    /// Code that reads a password rather than holding one: `getpass()`, `os.environ["PW"]`, `field.text`.
    private static let codeExpressionRx = try! NSRegularExpression(
        pattern: #"^[A-Za-z_][A-Za-z0-9_]*(?:[?!]?\.[A-Za-z_][A-Za-z0-9_]*)*(?:[(\[].*)?$"#)

    /// Words that follow a password keyword in prose or code, never as the password itself.
    private static let notPasswords: Set<String> = [
        "a", "an", "the", "in", "on", "at", "for", "to", "is", "not", "no", "my", "your", "our", "their", "this",
        "that",
        "it", "required", "needed", "incorrect", "wrong", "invalid", "correct", "empty", "blank", "missing", "set",
        "unset", "stored", "saved", "changed", "reset", "expired", "sorry", "hidden", "masked", "optional", "none",
        "null", "nil", "undefined", "true", "false", "string", "try", "await", "new", "self",
    ]

    /// RFC 3986 unreserved characters (`ALPHA / DIGIT / "-" / "." / "_" / "~"`).
    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Leading characters of a placeholder or an expression: `$PW`, `<password>`, `{pw}`, `[REDACTED]`, `***`, `==`.
    private static let placeholderStarts: Set<Character> = ["$", "<", "{", "[", "%", "*", "=", "("]
    private static let sentenceEnd = CharacterSet(charactersIn: "\"'`.,;)]}")

    // MARK: - Actions

    /// `text` with every credential redacted. Running it again changes nothing.
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let tokensRedacted = tokenRules.reduce(text) { text, rule in
            rule.0.stringByReplacingMatches(
                in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: rule.1)
        }
        return redactPasswords(tokensRedacted)
    }

    /// `text` with both pattern-matched credentials and any explicit `knownSecrets`
    /// (such as freshly vault-filled passwords or live TOTP codes) replaced with `[REDACTED]`.
    public static func redact(_ text: String, knownSecrets: [String]) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        let candidates =
            knownSecrets
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { $0.count >= 4 }
            .sorted { $0.count > $1.count }
        for secret in candidates {
            var variants: [String] = []
            var seen = Set<String>()
            func addVariant(_ value: String) {
                if seen.insert(value).inserted {
                    variants.append(value)
                }
            }

            addVariant(secret)
            if let rfcEncoded = secret.addingPercentEncoding(withAllowedCharacters: Self.rfc3986Unreserved) {
                let rfcLower = Self.lowercasingPercentEscapes(rfcEncoded)
                addVariant(rfcEncoded)
                addVariant(rfcLower)
                addVariant(rfcEncoded.replacingOccurrences(of: "%20", with: "+"))
                addVariant(rfcLower.replacingOccurrences(of: "%20", with: "+"))
            }
            if let queryEncoded = secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                let queryLower = Self.lowercasingPercentEscapes(queryEncoded)
                addVariant(queryEncoded)
                addVariant(queryLower)
            }
            for variant in variants.sorted(by: { $0.count > $1.count }) where output.contains(variant) {
                output = output.replacingOccurrences(of: variant, with: placeholder)
            }
        }
        return redact(output)
    }

    /// The JSON document `data` with every string value redacted, its structure and other values unchanged; nil when
    /// `data` is not JSON. Redacting decoded strings, not JSON text, keeps a secret with a quote or a backslash whole.
    public static func redactStrings(inJSON data: Data, knownSecrets: [String] = []) -> Data? {
        guard let tree = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        return try? JSONSerialization.data(
            withJSONObject: redactStrings(in: tree, knownSecrets: knownSecrets),
            options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys])
    }

    private static func redactStrings(in value: Any, knownSecrets: [String]) -> Any {
        switch value {
        case let text as String: knownSecrets.isEmpty ? redact(text) : redact(text, knownSecrets: knownSecrets)
        case let list as [Any]: list.map { redactStrings(in: $0, knownSecrets: knownSecrets) }
        case let object as [String: Any]: object.mapValues { redactStrings(in: $0, knownSecrets: knownSecrets) }
        default: value
        }
    }

    private static func redactPasswords(_ text: String) -> String {
        let source = text as NSString
        let output = NSMutableString(string: text)
        // Back to front, so each replacement leaves the earlier match ranges valid.
        for match in passwordRx.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let value = source.substring(with: match.range(at: 3))
            guard
                let secret = passwordValue(
                    value, keyword: source.substring(with: match.range(at: 1)),
                    separator: source.substring(with: match.range(at: 2)))
            else { continue }
            let inValue = (value as NSString).range(of: secret)
            output.replaceCharacters(
                in: NSRange(location: match.range(at: 3).location + inValue.location, length: inValue.length),
                with: placeholder)
        }
        return output as String
    }

    /// The part of `value` that is a password, without the quotes and sentence punctuation around it, or nil when
    /// `value` is a word, placeholder or expression. After `sudo password`, a prompt's `for <user>:` or a bare `pw=`,
    /// any other value is a password; after a looser `password is` or `password:`, only one of four or more
    /// characters with a digit or symbol is, so prose such as "the password is incorrect" stays.
    private static func passwordValue(_ value: String, keyword: String, separator: String) -> String? {
        guard let first = value.first, !placeholderStarts.contains(first) else { return nil }
        let secret = value.trimmingCharacters(in: sentenceEnd)
        let word = secret.trimmingCharacters(in: CharacterSet(charactersIn: "?!"))
        guard !word.isEmpty, !notPasswords.contains(word.lowercased()) else { return nil }
        if word.contains(where: { ".([".contains($0) }),
            codeExpressionRx.firstMatch(in: word, range: NSRange(location: 0, length: word.utf16.count)) != nil
        {
            return nil
        }
        let isAssignment = separator.contains(":") || separator.contains("=")
        if keyword.lowercased() == "pass" && !isAssignment { return nil }
        let isExplicit =
            keyword.lowercased().hasPrefix("sudo") || separator.lowercased().contains("for")
            || separator == "="
        if isExplicit { return secret }
        return word.count >= 4 && word.contains(where: { !$0.isLetter && $0 != "'" && $0 != "’" }) ? secret : nil
    }

    /// Lowercases only the hex digits inside `%XX` percent-escape triplets, leaving literal characters intact.
    private static func lowercasingPercentEscapes(_ encoded: String) -> String {
        let bytes = Array(encoded.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count {
                out.append(bytes[index])
                let first = bytes[index + 1]
                let second = bytes[index + 2]
                out.append((first >= UInt8(ascii: "A") && first <= UInt8(ascii: "F")) ? first + 32 : first)
                out.append((second >= UInt8(ascii: "A") && second <= UInt8(ascii: "F")) ? second + 32 : second)
                index += 3
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
