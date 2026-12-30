import Foundation
import OhmCore

/// What a server's command or address looks like on screen, with nothing in it that could be a credential.
extension OhmUserMCPServer.Transport {
    // MARK: - Static Variables

    private static let mask = "•••"
    private static let secretWords: Set<String> = [
        "key", "pass", "pwd", "auth", "authorization", "bearer", "cookie", "header", "pat", "jwt", "user",
    ]
    private static let secretParts = ["token", "secret", "passw", "apikey", "accesskey", "credential"]
    /// The short options that commonly take a key, a header or a login.
    private static let secretShortOptions: Set<Character> = ["k", "H", "u"]

    // MARK: - Variables

    var summary: String {
        switch self {
        case .stdio(let command, let args, _):
            Self.redacted([command] + args).map { word in
                word.contains(Self.mask) && !word.contains(where: \.isWhitespace)
                    ? word : ExternalAgentSetup.shellQuote(word)
            }.joined(separator: " ")
        case .http(let url, _, _): SecretRedactor.redact(Self.redactedWhole(url))
        }
    }

    // MARK: - Actions

    private static func isSecret(_ name: some StringProtocol) -> Bool {
        let words = String(name).replacing(/([a-z])([A-Z])/) { "\($0.1)-\($0.2)" }.lowercased()
        return secretParts.contains(where: words.contains)
            || words.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains {
                secretWords.contains(String($0))
            }
    }

    /// Whether the word after `word` is a secret: that of an option, as `--token x`, or of a header, as
    /// `Authorization: Bearer x`.
    private static func precedesSecret(_ word: String) -> Bool {
        if word.hasPrefix("-") {
            return !word.contains("=")
                && (isSecret(word) || word.count == 2 && word.last.map(secretShortOptions.contains) == true)
        }
        return word.hasSuffix(":") && isSecret(word) || ["bearer", "basic"].contains(word.lowercased())
    }

    /// `words` without the values of secret options, `--token x` and `--token=x`, and of variables, `NAME=x`. What
    /// follows a secret option is its value even when it looks like an option.
    private static func redacted(_ words: [String]) -> [String] {
        var masksNext = false
        return words.map { word in
            let isValue = masksNext
            // A value may stand before another one: its option may have had none, or it is the `Bearer` of a header.
            masksNext = precedesSecret(word)
            if isValue { return mask }
            if let short = word.wholeMatch(of: /-([A-Za-z])(=?)(.+)/.dotMatchesNewlines()),
                secretShortOptions.contains(Character(String(short.1))), !secretWords.contains(String(word.dropFirst()))
            {
                // The value stands right behind the letter, unless this is a long name such as `-key=x`.
                let name = word.dropFirst().prefix { $0 != "=" }
                return secretWords.contains(String(name)) ? "-\(name)=\(mask)" : "-\(short.1)\(short.2)\(mask)"
            }
            if let option = word.wholeMatch(of: /(--?[A-Za-z][\w.\-]*)=(.*)/.dotMatchesNewlines()) {
                return "\(option.1)=\(isSecret(option.1) ? mask : redacted(String(option.2)))"
            }
            if let variable = word.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*=/) { return variable.0 + mask }
            return redacted(word)
        }
    }

    /// `text` without the credentials of the addresses, headers and commands in it.
    private static func redacted(_ text: String) -> String {
        if let header = text.wholeMatch(of: /\s*([\w\-]+):\s.*/.dotMatchesNewlines()), isSecret(header.1) {
            return "\(header.1): \(mask)"
        }
        var text = redactedWhole(text)
        if text.contains(where: \.isWhitespace) {
            // A script for a shell, as in `sh -c "TOKEN='a b' server -H 'Authorization: Bearer c'"`. It is read as the
            // shell would, since a quoted value may hold spaces, with what follows an operator as a word of its own.
            let script = text.replacing(/\\\r?\n/, with: " ")
                .replacing(/([;&|(`])(?=[A-Za-z_][A-Za-z0-9_]*=|-)/) { "\($0.1) " }
            let hidden = redacted(HarnessToolKind.shellTokens(from: script)).joined(separator: " ")
            if hidden.contains(mask) { text = hidden }
        } else {
            text = text.replacing(/([A-Za-z][A-Za-z0-9+.\-]*:\/\/)(\S*)/) { "\($0.1)\(redactedAddress($0.2))" }
        }
        return SecretRedactor.redact(text)
    }

    /// `text` as one address when it starts like one, whatever is in it that should have been escaped.
    private static func redactedWhole(_ text: String) -> String {
        guard let address = text.wholeMatch(of: /([^\s:]+:\/\/)(.*)/.dotMatchesNewlines()) else { return text }
        return "\(address.1)\(redactedAddress(address.2))"
    }

    /// What follows the scheme, without a login, a query, a fragment and any part of the path that looks like a key.
    private static func redactedAddress(_ address: Substring) -> String {
        let authority = address.prefix { !"/?#".contains($0) }
        let host = authority.split(separator: "@", omittingEmptySubsequences: false).last ?? ""
        // A login with a character it should have escaped runs on past here.
        guard host.wholeMatch(of: /(\[[0-9A-Fa-f:.]*\]|[^:]*)(:\d*)?/) != nil else { return mask }
        let rest = address.dropFirst(authority.count)
        let path = rest.prefix { !"?#".contains($0) }.split(separator: "/", omittingEmptySubsequences: false).map {
            let isKey = $0.count >= 20 && $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter)
            let isLogin = $0.contains(":") && $0.contains("@")
            return isKey || isLogin || $0.contains("=") ? mask : String($0)
        }.joined(separator: "/")
        let login = authority.contains("@") ? "\(mask)@" : ""
        let query = rest.first(where: { "?#".contains($0) }).map { "\($0)\(mask)" } ?? ""
        return "\(login)\(host)\(path)\(query)"
    }
}
