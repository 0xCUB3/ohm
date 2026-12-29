import Foundation

/// A place in a web page, as the fragment of an ordinary link names it. It is data: showing one seeks the page's media
/// or scrolls to its text, and nothing in it can run, press a control or load an address.
public enum PagePlace: Hashable, Sendable {
    /// A moment of the page's video or audio, `#t=1501` (W3C Media Fragments).
    case moment(seconds: Double)
    /// Words the page shows, `#:~:text=first%20words` (Text Fragments), up to `end` when it names one.
    case passage(start: String, end: String?)
    /// The element with this `id`, `#installation`.
    case anchor(String)

    // MARK: - Static Variables

    /// The most words of a place that reach the page.
    private static let maximumText = 400

    // MARK: - Initializers

    /// The place a link's `fragment` names, still percent-encoded and without its `#`, and what is left of the fragment
    /// that belongs to the page's own address, as a single-page app's `/inbox` route does.
    static func parse(fragment: String) -> (place: PagePlace?, route: String?) {
        let directive = fragment.range(of: ":~:")
        let own = directive.map { String(fragment[..<$0.lowerBound]) } ?? fragment
        let isRoute = own.hasPrefix("/") || own.hasPrefix("!")
        let route = isRoute ? own : nil
        if let directive {
            let text = fragment[directive.upperBound...].split(separator: "&").first { $0.hasPrefix("text=") }
            return (text.flatMap { passage(String($0.dropFirst(5))) }, route)
        }
        guard !isRoute, !own.isEmpty else { return (nil, route) }
        if let time = own.split(separator: "&").first(where: { $0.hasPrefix("t=") }),
            let seconds = seconds(in: String(time.dropFirst(2)))
        {
            return (.moment(seconds: seconds), nil)
        }
        let id = own.removingPercentEncoding ?? own
        return (id.count <= maximumText ? .anchor(id) : nil, nil)
    }

    /// `[prefix-,]start[,end][,-suffix]`; the context terms only choose among repeats, so they are left out.
    private static func passage(_ raw: String) -> PagePlace? {
        let terms = raw.split(separator: ",").map(String.init)
            .filter { !$0.hasSuffix("-") && !$0.hasPrefix("-") }
            .map { ($0.removingPercentEncoding ?? $0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let start = terms.first else { return nil }
        return .passage(
            start: String(start.prefix(maximumText)),
            end: terms.dropFirst().first.map { String($0.prefix(maximumText)) })
    }

    /// `1501`, `1501.5`, `25:01`, `1:02:03`, `npt:90`, `90,120` (its start), and `1h2m3s` as seconds.
    public static func seconds(in raw: String) -> Double? {
        var text = raw.removingPercentEncoding ?? raw
        if text.hasPrefix("npt:") { text = String(text.dropFirst(4)) }
        text = text.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard !text.isEmpty, text.count <= 16 else { return nil }
        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
            guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
            let values = parts.compactMap { $0 }
            guard values.allSatisfy({ $0 >= 0 && $0.isFinite }), values.dropFirst().allSatisfy({ $0 < 60 }) else {
                return nil
            }
            return values.reduce(0) { $0 * 60 + $1 }
        }
        if let plain = Double(text) { return plain.isFinite && plain >= 0 ? plain : nil }
        guard let match = text.wholeMatch(of: /(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?/) else { return nil }
        let parts = [match.1, match.2, match.3].map { $0.flatMap { Double($0) } }
        guard parts.contains(where: { $0 != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }
}

/// A link to a place in a web page: the page's address, and the place there.
public struct PageReference: Hashable, Sendable {
    // MARK: - Variables

    /// The page's address without the place.
    public let page: URL
    public let place: PagePlace

    // MARK: - Initializers

    public init(page: URL, place: PagePlace) {
        self.page = page
        self.place = place
    }

    /// Only explicit time and text fragments travel separately from the opened address.
    /// Ordinary anchors and query parameters stay with the site.
    public init?(handoff link: URL) {
        guard let address = Address(link), let place = address.place else { return nil }
        if case .anchor = place { return nil }
        self.init(page: address.page, place: place)
    }

    /// The place `link` names, in the page it names or, for a bare `#…`, in `current`. A time written as the query's
    /// `t`, as many players' share links do, names a moment too. Nil for a link to a page alone.
    public init?(link: URL, in current: URL?) {
        guard
            let absolute =
                (link.scheme == nil ? current.flatMap { URL(string: link.relativeString, relativeTo: $0) } : link)?
                .absoluteURL, let address = Address(absolute)
        else { return nil }
        guard let place = address.place ?? address.queryMoment.map({ .moment(seconds: $0) }) else { return nil }
        self.page = address.page
        self.place = place
    }

    // MARK: - Actions - Matching

    /// Whether `url` shows this reference's page, wherever in it.
    public func isPage(_ url: URL) -> Bool {
        guard let mine = Address(page), let other = Address(url) else { return false }
        return mine.identity == other.identity
    }

    /// The link's address for a page this reference opens afresh.
    public var url: URL {
        guard let base = Address(page)?.page else { return page }
        // A text directive can follow an app route. A time would change the route itself.
        if base.fragment != nil, case .moment = place { return base }
        let separator = base.fragment == nil ? "#" : ""
        return URL(string: base.absoluteString + separator + place.fragment) ?? page
    }

    /// A web address taken apart into the page and the place in it.
    private struct Address {
        let page: URL
        let place: PagePlace?
        let queryMoment: Double?
        /// What two addresses of one page share: everything but the place and the query's own time.
        let identity: String

        init?(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
            else { return nil }
            let (place, route) = components.percentEncodedFragment.map(PagePlace.parse(fragment:)) ?? (nil, nil)
            components.percentEncodedFragment = route
            guard let page = components.url else { return nil }
            self.page = page
            self.place = place
            let items = components.percentEncodedQueryItems ?? []
            queryMoment = items.first { $0.name == "t" }?.value.flatMap(PagePlace.seconds(in:))
            let kept = items.filter { $0.name != "t" || PagePlace.seconds(in: $0.value ?? "") == nil }
            components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
            components.scheme = "https"
            components.host = components.host?.lowercased()
            if components.percentEncodedPath.isEmpty { components.percentEncodedPath = "/" }
            identity = components.string ?? page.absoluteString
        }
    }
}

extension PagePlace {
    // MARK: - Actions - Reading position

    /// Only the visible text node at the reading line, never a container's text or a selection.
    /// Check the address in the document too, in case navigation raced the evaluation.
    public static func captureScript(at address: URL) -> String {
        """
        (() => {
        if (document.hidden || location.href !== new URL(\(ProbeScript.encodeJSONString(address.absoluteString))).href) return null;
        \(PageMediaScript.mainMediaJSHelper)
        const excluded = 'input, textarea, select, form, [contenteditable], [role="textbox"], [role="searchbox"], [aria-hidden="true"], [inert]';
        const isAmbientMedia = (m) => {
          if (!m.muted) return false;
          const r = m.getBoundingClientRect();
          return m.loop || r.width * r.height < 40000;
        };
        const media = pageMedia().filter(m =>
          !m.ended && m.currentTime > 0 && Number.isFinite(m.duration) && !m.closest(excluded) && !isAmbientMedia(m));
        const playing = media.find(m => !m.paused) || media.find(m => {
          const r = m.getBoundingClientRect();
          return r.height > 0 && r.bottom > 0 && r.top < innerHeight;
        });
        if (playing) return Math.round(playing.currentTime * 100) / 100;
        if (document.designMode === 'on') return null;
        for (const fraction of [0.33, 0.45, 0.57]) {
          const x = innerWidth / 2, y = innerHeight * fraction;
          const hit = document.elementFromPoint(x, y);
          if (!hit || hit.closest(excluded)) continue;
          const caret = document.caretPositionFromPoint?.(x, y) || document.caretRangeFromPoint?.(x, y);
          const node = caret?.offsetNode || caret?.startContainer;
          if (node?.nodeType !== Node.TEXT_NODE || !hit.contains(node)) continue;
          const el = node.parentElement;
          if (el.isContentEditable || el.closest(excluded) || !el.closest('p, li, blockquote, article, main, section, pre')) continue;
          if (getComputedStyle(el).webkitTextSecurity !== 'none') continue;
          const offset = caret.offset ?? caret.startOffset;
          let words = node.data.slice(Math.max(0, offset - 32), offset + 80);
          if (offset > 32) words = words.replace(/^\\S*\\s/, '');
          if (offset + 80 < node.length) words = words.replace(/\\s\\S*$/, '');
          words = words.replace(/\\s+/g, ' ').trim();
          if (words.length >= 16) return words;
        }
        return null;
        })()
        """
    }

    public init?(captured value: Any?) {
        if let seconds = value as? Double, seconds > 0, seconds.isFinite, seconds < Double(Int.max) {
            self = .moment(seconds: seconds)
        } else if let text = value as? String, !text.isEmpty, text.count <= Self.maximumText {
            self = .passage(start: text, end: nil)
        } else {
            return nil
        }
    }

    // MARK: - Actions - Links

    /// The place as the fragment of a link, without its `#`.
    public var fragment: String {
        switch self {
        case .moment(let seconds):
            "t=" + (seconds.rounded() == seconds ? String(Int(seconds)) : String(seconds))
        case .passage(let start, let end):
            ":~:text=" + [start, end].compactMap { $0 }.map(Self.encoded).joined(separator: ",")
        case .anchor(let id): Self.encoded(id)
        }
    }

    private static func encoded(_ text: String) -> String {
        // A comma, dash or ampersand separates the terms of a text directive, and a parenthesis ends a Markdown link.
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "._~"))) ?? ""
    }

    // MARK: - Actions - Replies

    /// `markdown` with its places in `page` as whole links: a bare `#…` link gets the page's address, and a time
    /// written on its own, such as 25:01, becomes a link while the page has media at least that long. Code, existing
    /// links and longer runs of digits stay as they are.
    public static func linking(_ markdown: String, in page: URL, mediaSeconds: Double?) -> String {
        guard page.scheme?.lowercased().hasPrefix("http") == true, let base = PageBase(page) else { return markdown }
        var out: [Substring] = []
        var fence: Substring?
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop(while: \.isWhitespace)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                out.append(line)
            } else if let mark = ["```", "~~~", "$$"].first(where: trimmed.hasPrefix) {
                // `$$x$$` on one line opens and closes at once.
                if mark != "$$" || !trimmed.dropFirst(2).contains("$$") { fence = Substring(mark) }
                out.append(line)
            } else {
                out.append(Substring(linkingLine(line, base: base, mediaSeconds: mediaSeconds)))
            }
        }
        return out.joined(separator: "\n")
    }

    private struct PageBase {
        let address: String
        init?(_ page: URL) {
            guard var components = URLComponents(url: page, resolvingAgainstBaseURL: true) else { return nil }
            components.percentEncodedFragment = nil
            guard let address = components.string else { return nil }
            // A parenthesis in the address would end the Markdown link early.
            self.address = address.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        }
    }

    /// What is already code, a link or an address comes first, so no time inside one is touched; then a bare `#…` link;
    /// then a time on its own, which clock times (`9:30 PM`, `14:30:28 EST`, `14:30:50Z`) and longer numbers are not.
    private static let places = try? NSRegularExpression(
        pattern: #"(`+[^`]*`+|!?\[[^\]]*\]\((?!#)[^)]*\)|<https?:[^>]*>|(?<!\()https?://\S+)"#
            + #"|\]\((#[^)\s]+)\)"#
            + #"|(?<![\d:./\-\w])((?:\d{1,2}:)?\d{1,3}:[0-5]\d)"#
            + #"(?![\d:\w]|\.\d|[*_]*\s*(?:[AaPp]\.?[Mm]|"#
            + #"(?:AC|AE|AK|AW|C|E|H|M|NZ|P)[SD]T|[ECMP]T|UTC|GMT|BST|CEST?|EEST?|IST|JST|KST)\b"#
            + #"|[+-]\d{2}:?\d{2}\b|Z\b)"#)

    private static func linkingLine(_ text: Substring, base: PageBase, mediaSeconds: Double?) -> String {
        let line = String(text)
        guard let places, line.contains("](#") || (mediaSeconds != nil && line.contains(":")) else { return line }
        var out = ""
        var cursor = line.startIndex
        for match in places.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let range = Range(match.range, in: line) else { continue }
            out += line[cursor..<range.lowerBound]
            cursor = range.upperBound
            if let place = Range(match.range(at: 2), in: line) {
                out += "](\(base.address)\(line[place]))"
            } else if let time = Range(match.range(at: 3), in: line), let limit = mediaSeconds, limit.isFinite,
                let seconds = seconds(in: String(line[time])), seconds <= limit, !isLabel(range, in: line)
            {
                out += "[\(line[time])](\(base.address)#t=\(Int(seconds)))"
            } else {
                out += line[range]
            }
        }
        return out + line[cursor...]
    }

    /// Whether the characters at `range` lie in the label of a Markdown link that follows them.
    private static func isLabel(_ range: Range<String.Index>, in line: String) -> Bool {
        guard let close = line[range.upperBound...].firstIndex(where: { $0 == "[" || $0 == "]" }), line[close] == "]"
        else { return false }
        return line[line.index(after: close)...].hasPrefix("(")
    }
}
