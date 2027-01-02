import Foundation

/// The web destination for references in a chat. Never stores the Git remote or its credentials.
public struct ChatRepository: Hashable, Codable, Sendable {
    // MARK: - Static Variables

    /// In prose a path like src/main.swift#40 usually points to a line in a file.
    private static let fileExtensions: Set<String> = [
        "c", "cc", "cpp", "cs", "css", "dart", "go", "h", "hpp", "html", "java", "js", "jsx", "json", "kt",
        "m", "md", "mjs", "mm", "php", "py", "rb", "rs", "sh", "sql", "svelte", "swift", "ts", "tsx", "vue",
        "xml", "yaml", "yml",
    ]

    // MARK: - Types

    public enum Forge: String, Hashable, Codable, Sendable {
        case github, gitlab

        // MARK: - Static Variables

        private static let syntax: [Forge: Syntax] = [
            .github: Syntax(
                prefix: "gh", issues: "issues", mergeRequests: nil, sectionMarker: nil, minimumEnterpriseLabels: 3,
                acceptsNamespace: { $0.wholeMatch(of: /[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)*/) != nil }),
            .gitlab: Syntax(
                prefix: "gl", issues: "-/issues", mergeRequests: ("!", "-/merge_requests"), sectionMarker: "-",
                minimumEnterpriseLabels: 2,
                acceptsNamespace: {
                    $0.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(ChatRepository.validSegment)
                }),
        ]

        // MARK: - Types

        private struct Syntax: Sendable {
            let prefix: String
            let issues: String
            let mergeRequests: (marker: Substring, path: String)?
            /// What sets a project's own pages apart from projects nested below its name.
            let sectionMarker: Substring?
            let minimumEnterpriseLabels: Int
            let acceptsNamespace: @Sendable (Substring) -> Bool
        }

        // MARK: - Initializers

        fileprivate init?(host: String) {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard host.utf8.count <= 253, labels.count >= 2,
                labels.allSatisfy({ $0.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/) != nil })
            else { return nil }
            if host == "github.com" || host.hasSuffix(".ghe.com") {
                self = .github
                return
            }
            // Reject non-repository subdomains and lookalikes with a suffix after the public host.
            guard !host.hasSuffix(".github.com"), let service = Forge(rawValue: String(labels[0])),
                !host.hasPrefix("\(service.rawValue).com."), let syntax = Self.syntax[service],
                labels.count >= syntax.minimumEnterpriseLabels
            else { return nil }
            self = service
        }

        // MARK: - Actions - Paths

        fileprivate func section(marker: Substring?, prefix: Substring?) -> String? {
            guard let syntax = Self.syntax[self] else { return nil }
            if let prefix { return prefix.lowercased() == syntax.prefix ? syntax.issues : nil }
            if marker == "#" { return syntax.issues }
            guard let merge = syntax.mergeRequests, marker == merge.marker else { return nil }
            return merge.path
        }

        fileprivate func accepts(namespace: Substring) -> Bool {
            Self.syntax[self]?.acceptsNamespace(namespace) == true
        }

        /// Whether a path that goes on with `section` after a project's name is still in that project.
        fileprivate func accepts(section: Substring?) -> Bool {
            guard let section, let marker = Self.syntax[self]?.sectionMarker else { return true }
            return section == marker
        }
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
        } else if let ssh = remoteURL.wholeMatch(of: #/ssh://(?:[^/@:?#\s]+@)?([^/:]+)(?::(22|443))?/(.+?)/?/#) {
            guard ssh.2 != "443" || ssh.1.lowercased() == "ssh.github.com" else { return nil }
            remote = (ssh.1, ssh.3)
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
        let host = host == "ssh.github.com" ? "github.com" : host
        guard let forge = Forge(host: host), forge.accepts(namespace: namespace[...]),
            Self.validSegment(name[...])
        else { return nil }
        self.forge = forge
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

    private static func validSegment(_ segment: Substring) -> Bool {
        segment != "." && !segment.contains("..") && segment.wholeMatch(of: /[A-Za-z0-9_.-]+/) != nil
    }

    /// Whether `url` is the repository's own page or one in it, such as an issue, a pull request or a file.
    public func contains(_ url: URL) -> Bool {
        guard ["https", "http"].contains(url.scheme?.lowercased()), url.host()?.lowercased() == host, url.port == nil
        else { return false }
        let project = "\(namespace)/\(name)".lowercased().split(separator: "/")
        let path = url.standardized.path().split(separator: "/")
        return path.prefix(project.count).map { $0.lowercased() } == project.map(String.init)
            && forge.accepts(section: path.dropFirst(project.count).first)
    }

    // MARK: - Actions - References

    /// Ranges belong to the original text, including its spelling and capitalization.
    public func matches(in text: String) -> [Reference] {
        guard text.contains("#") || text.contains("!") || (text.contains("-") && text.contains(/[Gg][HhLl]-/))
        else { return [] }
        // Consume whole URLs so a query or fragment never becomes a qualified reference.
        let pattern =
            #/
            (?:[A-Za-z][A-Za-z0-9+.-]{0,15}://|www\.)[^\s<>]+
            |
            (?:^|[^\w./\\&@-])
            (
                (?: ((?:[A-Za-z0-9_][A-Za-z0-9_.-]*/)+[A-Za-z0-9_.-]+)? ([\#!]) | ([Gg][HhLl])- )
                ([1-9][0-9]{0,8})
            )
            (?!\w)
            /#
        return text.matches(of: pattern).compactMap { match in
            let (_, label, qualifier, marker, prefix, number) = match.output
            guard let label, let number, let section = forge.section(marker: marker, prefix: prefix) else { return nil }
            if marker == "#", qualifier == nil, [3, 4, 6, 8].contains(number.count),
                Self.isColor(label, in: text)
            {
                return nil
            }
            guard let path = project(qualifiedBy: qualifier) else { return nil }
            guard let url = URL(string: "https://\(host)/\(path)/\(section)/\(number)") else { return nil }
            return Reference(range: label.startIndex..<label.endIndex, url: url)
        }
    }

    private static func isColor(_ label: Substring, in text: String) -> Bool {
        // Horizontal whitespace keeps context on the same line, including after Markdown turns LF into U+2028.
        let before = text[..<label.startIndex].suffix(80)
        let after = text[label.endIndex...].prefix(80)
        let property = #/\b(?:color|fill|stroke|background|accent|rgb|hex|border)\h*[:=(]?\h*$/#
        let border = #/\bborder\h*:\h*(?:[0-9.]+(?:px|em|rem)\h+)?(?:solid|dashed|dotted|double)\h+$/#
        if before.contains(property.ignoresCase()) || before.contains(border.ignoresCase()) { return true }
        let from = #/\bfrom\h+\#[0-9a-f]{3,8}\h+to\h+$/#
        if before.contains(from.ignoresCase()) { return true }
        if before.contains(/\bfrom\h+$/.ignoresCase()) {
            return after.prefixMatch(of: #/\h+to\h+\#[0-9a-f]{3,8}\b/#.ignoresCase()) != nil
        }
        return before.contains(/\buse\h+$/.ignoresCase())
            && after.prefixMatch(of: /\h+for\h+(?:text|background|borders?|fill|stroke)\b/.ignoresCase()) != nil
    }

    private func project(qualifiedBy qualifier: Substring?) -> String? {
        guard let qualifier else { return "\(namespace)/\(name)" }
        guard let slash = qualifier.lastIndex(of: "/"), forge.accepts(namespace: qualifier[..<slash]) else {
            return nil
        }
        let project = qualifier[qualifier.index(after: slash)...]
        guard Self.validSegment(project) else { return nil }
        if let dot = project.lastIndex(of: ".") {
            let suffix = project[project.index(after: dot)...]
            if Self.fileExtensions.contains(suffix.lowercased()) { return nil }
        }
        return String(qualifier)
    }
}
