/// What another device may name in one of this one's Git repositories. Anything else could pass for an option or a
/// path once it is an argument of `git`.
public enum GitName {
    // MARK: - Static Variables

    private static let ohmRefPrefix = "refs/ohm/"

    // MARK: - Actions

    /// Whether `name` is a full commit SHA, 40 lowercase hexadecimal digits.
    public static func isCommitSHA(_ name: String) -> Bool {
        name.utf8.count == 40
            && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// Whether `name` is a ref of Ohm's own, under `refs/ohm/`.
    public static func isOhmRef(_ name: String) -> Bool {
        name.hasPrefix(ohmRefPrefix) && isSafeRef(name)
    }

    /// Whether `name` has the syntax of a branch or ref, without traversal, lock suffixes or option prefixes.
    public static func isSafeRef(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains(".."), !name.contains("@{") else { return false }
        let isPlain = name.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x2E || byte == 0x2F || byte == 0x5F
        }
        // An empty part is a slash at either end, or two in a row.
        return isPlain
            && name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
                !part.isEmpty && !part.hasPrefix(".") && !part.hasSuffix(".") && !part.hasSuffix(".lock")
            }
    }
}
