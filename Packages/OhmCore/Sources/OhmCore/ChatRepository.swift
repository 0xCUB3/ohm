import Foundation

/// The web destination for references in a chat. Never stores the Git remote or its credentials.
public struct ChatRepository: Hashable, Codable, Sendable {
    // MARK: - Types

    public enum Forge: String, Hashable, Codable, Sendable {
        case github, gitlab
    }

    public struct Reference: Hashable, Sendable {
        public let range: Range<String.Index>
        public let url: URL
    }

    // MARK: - Variables

    public let forge: Forge
    public let host: String
    public let namespace: String
    public let name: String

    // MARK: - Initializers

    public init?(remoteURL: String) {
        // Read the original spelling before URL normalization can resolve traversal or encode invalid characters.
        let remote: (host: Substring, path: Substring)
        if let https = remoteURL.wholeMatch(of: #/https://(?:[^/@?#\s]+@)?([^/:]+)(?::443)?/(.+?)/?/#) {
            remote = (https.1, https.2)
        } else if let ssh = remoteURL.wholeMatch(of: #/ssh://(?:[^/@:?#\s]+@)?([^/:]+)(?::22)?/(.+?)/?/#) {
            remote = (ssh.1, ssh.2)
        } else if let scp = remoteURL.wholeMatch(of: #/(?:[^/@:?#\s]+@)?([^/:]+):([^/].*?)/?/#) {
            remote = (scp.1, scp.2)
        } else {
            return nil
        }
        guard remote.host.allSatisfy(\.isASCII), let slash = remote.path.lastIndex(of: "/") else { return nil }
        let path = remote.path
        let name = path[path.index(after: slash)...]
        self.init(
            host: remote.host.lowercased(), namespace: String(path[..<slash]),
            name: String(name.hasSuffix(".git") ? name.dropLast(4) : name))
    }

    private init?(host: String, namespace: String, name: String) {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2,
            labels.allSatisfy({ $0.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/) != nil })
        else { return nil }
        if host == "github.com" || host.hasSuffix(".github.com") {
            forge = .github
        } else {
            // Recognize explicit forge names on enterprise hosts, never a public domain with a suffix added.
            guard let service = Forge(rawValue: String(labels[0])),
                !host.hasPrefix("\(service.rawValue).com."),
                service == .gitlab || labels.count >= 3
            else { return nil }
            forge = service
        }
        guard Self.valid(namespace: namespace, for: forge), Self.validSegment(name[...]) else { return nil }
        self.host = host
        self.namespace = namespace
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let forge = try values.decode(Forge.self, forKey: .forge)
        guard
            let repository = try Self(
                host: values.decode(String.self, forKey: .host),
                namespace: values.decode(String.self, forKey: .namespace),
                name: values.decode(String.self, forKey: .name)), repository.forge == forge
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .host, in: values, debugDescription: "Invalid chat repository")
        }
        self = repository
    }

    // MARK: - Actions - Paths

    private static func valid(namespace: String, for forge: Forge) -> Bool {
        if forge == .github { return namespace.wholeMatch(of: /[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*/) != nil }
        return namespace.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(validSegment)
    }

    private static func validSegment(_ segment: Substring) -> Bool {
        segment != "." && !segment.contains("..") && segment.wholeMatch(of: /[A-Za-z0-9_.-]+/) != nil
    }

    // MARK: - Actions - References

    /// Ranges belong to the original text, including its spelling and capitalization.
    public func matches(in text: String) -> [Reference] {
        guard
            text.contains("#") || (forge == .gitlab && text.contains("!"))
                || (text.contains("-") && text.contains(/[Gg][HhLl]-/))
        else { return [] }
        // Consume whole URLs so a query or fragment never becomes a qualified reference.
        let pattern =
            #/
            (?:[A-Za-z][A-Za-z0-9+.-]{0,15}://|www\.)[^\s<>]+
            |
            (?:^|[^\w./\\&@-])
            (
                (?: ([A-Za-z0-9_][A-Za-z0-9_./-]*)? ([\#!]) | ([Gg][HhLl])- )
                ([1-9][0-9]{0,8})
            )
            (?!\w)
            /#
        return text.matches(of: pattern).compactMap { match in
            let (_, label, qualifier, marker, prefix, number) = match.output
            guard let label, let number else { return nil }
            if let prefix, prefix.lowercased() != (forge == .github ? "gh" : "gl") { return nil }
            let isMerge = marker == "!"
            guard !isMerge || forge == .gitlab else { return nil }
            if marker == "#", qualifier == nil, [3, 4, 6, 8].contains(number.count),
                Self.isColorContext(text[..<label.startIndex])
            {
                return nil
            }
            guard let path = project(qualifiedBy: qualifier) else { return nil }
            let section = forge == .github ? "issues" : isMerge ? "-/merge_requests" : "-/issues"
            guard let url = URL(string: "https://\(host)/\(path)/\(section)/\(number)") else { return nil }
            return Reference(range: label.startIndex..<label.endIndex, url: url)
        }
    }

    private static func isColorContext(_ before: Substring) -> Bool {
        let color = #/\b(?:(?:color|fill|stroke|background|border)\s*:[^;{}\n]*|(?:rgb|hex)\s*[:(]?\s*)$/#
        return before.suffix(80).contains(color.ignoresCase())
    }

    private func project(qualifiedBy qualifier: Substring?) -> String? {
        guard let qualifier else { return "\(namespace)/\(name)" }
        var owner = namespace
        var project = name
        if let slash = qualifier.lastIndex(of: "/") {
            owner = String(qualifier[..<slash])
            project = String(qualifier[qualifier.index(after: slash)...])
        } else if forge == .github {
            owner = String(qualifier)
        } else {
            project = String(qualifier)
        }
        guard Self.valid(namespace: owner, for: forge), Self.validSegment(project[...]) else { return nil }
        return "\(owner)/\(project)"
    }
}
