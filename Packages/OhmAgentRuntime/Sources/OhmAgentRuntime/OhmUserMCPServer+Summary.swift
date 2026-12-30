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
        case .http(let url, _, _): Self.redacted(url)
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

    /// Whether the word after `option` is a secret.
    private static func takesSecret(_ option: String) -> Bool {
        isSecret(option) || option.count == 2 && option.last.map(secretShortOptions.contains) == true
    }

    /// `words` without the values of secret options, `--token x` and `--token=x`, and of variables, `NAME=x`. What
    /// follows a secret option is its value even when it looks like an option.
    private static func redacted(_ words: [String]) -> [String] {
        var masksNext = false
        return words.map { word in
            let isOption = word.wholeMatch(of: /--?[A-Za-z][\w.\-]*(=.*)?/.dotMatchesNewlines()) != nil
            if masksNext {
                // The one before may have had no value, and this one be a secret option after all.
                masksNext = isOption && !word.contains("=") && takesSecret(word)
                return mask
            }
            guard isOption else {
                if let variable = word.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*=/) { return variable.0 + mask }
                return redacted(word)
            }
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            if parts.count == 2 { return "\(name)=\(isSecret(name) ? mask : redacted(String(parts[1])))" }
            if !name.hasPrefix("--"), let short = name.dropFirst().first, secretShortOptions.contains(short) {
                // The value may stand right behind the letter.
                if name.count > 2, !isSecret(name) { return "-\(short)\(mask)" }
            }
            masksNext = takesSecret(name)
            return name
        }
    }

    /// `text` without the credentials of the addresses, headers and commands in it.
    private static func redacted(_ text: String) -> String {
        var text = text
        if let address = text.wholeMatch(of: /([^\s:]+:\/\/)(.*)/.dotMatchesNewlines()) {
            // All of it is one address, whatever is in it that should have been escaped.
            text = "\(address.1)\(redactedAddress(address.2))"
        }
        text = text.replacing(/([A-Za-z][A-Za-z0-9+.\-]*:\/\/)(\S*)/) { "\($0.1)\(redactedAddress($0.2))" }
        if let header = text.wholeMatch(of: /\s*([\w\-]+):\s.*/.dotMatchesNewlines()), isSecret(header.1) {
            return "\(header.1): \(mask)"
        }
        if text.contains(where: \.isWhitespace) {
            // A script for a shell, as in `sh -c "TOKEN='a b' server --key c"`.
            text = text.replacing(/([A-Za-z_][A-Za-z0-9_]*=)("[^"]*"|'[^']*')/) { "\($0.1)\(mask)" }
            text = redacted(text.split(whereSeparator: \.isWhitespace).map(String.init)).joined(separator: " ")
        }
        return SecretRedactor.redact(text)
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
