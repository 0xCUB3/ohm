using System.Buffers;
using System.Globalization;
using System.Text;

using OhmKernel.Domain;

namespace OhmKernel.Contracts;

#region Types

/// What an address surface shows for an address: the host it names, with any
/// port it spells, and the rest of it, or the whole spelling as `Domain` when
/// it names no host. It is display text only; nothing navigates, compares or
/// copies by it.
public sealed record AddressLines(string Domain, string? Route);

#endregion

/// A web page's address as a page, a person or a record spelled it. A page's
/// fragment only points within it, and escaping a character an address cannot
/// hold changes nothing it names, so two spellings that differ only there name
/// one page; an address that is not http or https compares as spelled.
public readonly record struct WebAddress(string Spelling) {
    #region Static Variables

    private const string Hex = "0123456789ABCDEF";

    /// What a path holds besides letters and digits: RFC 3986's unreserved
    /// characters, its sub-delimiters, `:`, `@` and `/`. A query and a
    /// fragment also hold `?`.
    private const string PathCharacters = "-._~!$&'()*+,;=:@/";
    private const string QueryCharacters = PathCharacters + "?";

    /// What a host names besides letters, digits and escapes: RFC 3986's
    /// unreserved characters and its sub-delimiters. A bracketed literal also
    /// holds `:`.
    private const string HostCharacters = "-._~!$&'()*+,;=";
    private const string LiteralCharacters = HostCharacters + ":";

    /// The prefix an address field leaves off the host it shows, in any case.
    private const string WorldWideWeb = "www.";

    /// The prefix of a host label spelled in IDNA's ASCII form, first and
    /// after another label.
    private const string EncodedLabel = "xn--";
    private const string LaterEncodedLabel = "." + EncodedLabel;

    /// Reads an international host name in either form, unassigned code
    /// points and names outside the strict ASCII rules included, as the
    /// core's other IDNA readers do.
    private static readonly IdnMapping Idna = new() { AllowUnassigned = true, UseStd3AsciiRules = false };

    /// Decodes escapes as UTF-8, refusing bytes that spell none.
    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    #endregion

    #region Variables

    /// The address history keeps for the page: an http or https address
    /// without its fragment, or null for one history does not keep.
    public string? Normalized => Uri.TryCreate(Spelling, UriKind.Absolute, out var value)
        && WebScheme.Named(value.Scheme) is not null ? Spelling.Split('#', 2)[0] : null;

    /// The web origin a page at this address belongs to, with its host in
    /// ASCII, or null for an address that is not http or https.
    public SiteOrigin? Origin => Uri.TryCreate(Spelling, UriKind.Absolute, out var value) && WebScheme.Named(value.Scheme) is not null
        && value.IdnHost.Length > 0 ? new SiteOrigin(value.Scheme, value.IdnHost, value.Port) : null;

    /// The website a page at this address belongs to, by its registrable
    /// domain, or null for an address that is not http or https.
    internal string? Website => Origin is { } origin ? SiteDomain.Registrable(origin.Host) : null;

    /// Where an http or https address points: its host, a port other than the
    /// scheme's own, its path, "/" when it has none, and its query. Null for
    /// any other address.
    public string? Location => Uri.TryCreate(Spelling, UriKind.Absolute, out var value) && WebScheme.Named(value.Scheme) is not null
        ? value.GetComponents(UriComponents.Host | UriComponents.Port | UriComponents.PathAndQuery, UriFormat.UriEscaped) : null;

    /// Whether the address shows a web page, or a blank one, rather than one
    /// of the browser's own, an extension's or a file.
    public bool IsWebPage => Normalized is not null || Spelling == "about:blank";

    /// The spelling with each character its path, query or fragment cannot
    /// hold escaped as UTF-8, and each `%` that starts no escape escaped too.
    /// Every escape it already spells, and everything before its path, stays
    /// as spelled, so the address names what it named, and escaping it again
    /// changes nothing. The Apple platforms read an address this way, so the
    /// escapes a page used reach the engine again unchanged.
    public string Escaped {
        get {
            int start = PathStart(Spelling);
            int fragment = Spelling.IndexOf('#', start);
            int end = fragment < 0 ? Spelling.Length : fragment;
            int query = Spelling.IndexOf('?', start, end - start);
            var escaped = new StringBuilder(Spelling.Length + 16).Append(Spelling, 0, start);
            AppendEscaped(escaped, Spelling[start..(query < 0 ? end : query)], PathCharacters);
            if (query >= 0) AppendEscaped(escaped.Append('?'), Spelling[(query + 1)..end], QueryCharacters);
            if (fragment >= 0) AppendEscaped(escaped.Append('#'), Spelling[(fragment + 1)..], QueryCharacters);
            return escaped.ToString();
        }
    }

    /// What names the page: an http or https address escaped and without its
    /// fragment, and any other as spelled.
    private string Page => Normalized is { } page ? new WebAddress(page).Escaped : Spelling;

    #endregion

    #region Actions - Comparison

    /// Whether both addresses name one page. Everything that asks "is this
    /// still the page I captured?", such as a favicon or a saved address,
    /// asks it here, so a fragment, a scheme history does not keep, or an
    /// engine that escapes more than the page did cannot make one page look
    /// like two.
    public bool IsSamePage(WebAddress other) => Page == other.Page;

    /// Whether this http or https address is the one `schemeless`, an
    /// address spelled without its scheme, names when read with this
    /// address's own scheme, ignoring case. A port it spells must be this
    /// address's port; with none, the scheme's own is.
    public bool IsAt(string schemeless) => Uri.TryCreate(Spelling, UriKind.Absolute, out var value)
        && WebScheme.Named(value.Scheme) is not null
        && string.Equals(Location, new WebAddress($"{value.Scheme}://{schemeless}").Location, StringComparison.OrdinalIgnoreCase);

    #endregion

    #region Actions - Display

    /// What an address field shows for this address, as the Mac's
    /// `BrowserAddressPresentation` reads it: for one with an authority, its
    /// host with a leading `www.` left off in any case, and the port it
    /// spells, as a number; and its path, query and fragment as spelled, with
    /// no dot segment resolved, a lone `/` and an empty query or fragment
    /// left out, and escapes decoded where they spell UTF-8. The host keeps
    /// the case it is spelled in, unless it names an international domain,
    /// which shows decoded. An authority without a scheme counts. An address
    /// with no host, or a malformed one, shows whole as `Domain`. Null for an
    /// empty spelling, and for one longer than a Space holds, so publishing it
    /// stays bounded.
    public AddressLines? Display() {
        if (Spelling.Length == 0 || Spelling.Length > AddressResolution.MaximumUrlLength) return null;
        int start = AuthorityStart(Spelling);
        int end = start < 0 ? -1 : Spelling.IndexOfAny(['/', '?', '#'], start);
        if (start >= 0 && end < 0) end = Spelling.Length;
        return start >= 0 && DisplayedHost(Spelling[start..end]) is { } domain
            ? new AddressLines(domain, DisplayedRoute(end))
            : new AddressLines(Spelling, Route: null);
    }

    /// The host and port `authority` shows, leaving off any user information,
    /// or null when it names no host or spells one or its port malformed.
    private static string? DisplayedHost(string authority) {
        var named = authority[(authority.LastIndexOf('@') + 1)..];
        bool literal = named.StartsWith('[');
        int portStart = literal ? named.IndexOf(']') + 1 : named.IndexOf(':');
        if (literal && portStart == 0) return null;
        if (portStart < 0) portStart = named.Length;
        if (portStart < named.Length && named[portStart] != ':') return null;
        var host = named[..portStart];
        var port = portStart < named.Length ? named[(portStart + 1)..] : "";
        if (host.Length == 0 || literal && host.Length < 3
            || !Holds(literal ? host[1..^1] : host, literal ? LiteralCharacters : HostCharacters, allowsUnicode: !literal)) return null;
        int? number = null;
        if (port.Length > 0) {
            if (!int.TryParse(port, NumberStyles.None, CultureInfo.InvariantCulture, out int value)) return null;
            number = value;
        }
        string? shown;
        if (!literal && (!Ascii.IsValid(host) || host.StartsWith(EncodedLabel, StringComparison.OrdinalIgnoreCase)
            || host.Contains(LaterEncodedLabel, StringComparison.OrdinalIgnoreCase))) {
            try {
                shown = Idna.GetUnicode(Idna.GetAscii(host));
            } catch (ArgumentException) {
                return null;
            }
        } else {
            shown = Decoded(host);
        }
        if (shown is null) return null;
        if (shown.StartsWith(WorldWideWeb, StringComparison.OrdinalIgnoreCase)) shown = shown[WorldWideWeb.Length..];
        return number is { } at ? $"{shown}:{at.ToString(CultureInfo.InvariantCulture)}" : shown;
    }

    /// The path, query and fragment from `start` an address field shows, or
    /// null when there are none to show. Each part that holds a character an
    /// address cannot, or a `%` that starts no escape, is escaped whole first,
    /// as Foundation's `URLComponents` holds it, so its escapes show as
    /// spelled; the route then shows decoded when its escapes spell UTF-8,
    /// and escaped otherwise.
    private string? DisplayedRoute(int start) {
        int fragment = Spelling.IndexOf('#', start);
        int end = fragment < 0 ? Spelling.Length : fragment;
        int query = Spelling.IndexOf('?', start, end - start);
        var path = Spelling[start..(query < 0 ? end : query)];
        var route = new StringBuilder(Spelling.Length - start + 16);
        if (path != "/") AppendHeld(route, path, PathCharacters);
        if (query >= 0 && query + 1 < end) AppendHeld(route.Append('?'), Spelling[(query + 1)..end], QueryCharacters);
        if (fragment >= 0 && fragment + 1 < Spelling.Length) AppendHeld(route.Append('#'), Spelling[(fragment + 1)..], QueryCharacters);
        if (route.Length == 0) return null;
        var escaped = route.ToString();
        return Decoded(escaped) ?? escaped;
    }

    /// Where the authority of `spelling` starts: after its scheme's `//`, or
    /// after a leading `//` when it names no scheme; -1 when it has none.
    private static int AuthorityStart(string spelling) {
        if (spelling.StartsWith("//", StringComparison.Ordinal)) return 2;
        int colon = SchemeEnd(spelling);
        return colon > 0 && string.CompareOrdinal(spelling, colon + 1, "//", 0, 2) == 0 ? colon + 3 : -1;
    }

    /// Whether `part` holds only letters, digits, escapes and `allowed`, and,
    /// with `allowsUnicode`, characters outside ASCII.
    private static bool Holds(string part, string allowed, bool allowsUnicode = false) {
        for (int index = 0; index < part.Length; index++) {
            char character = part[index];
            bool escape = character == '%';
            if (escape && (index + 2 >= part.Length || !char.IsAsciiHexDigit(part[index + 1]) || !char.IsAsciiHexDigit(part[index + 2])))
                return false;
            if (!escape && !char.IsAsciiLetterOrDigit(character) && !allowed.Contains(character, StringComparison.Ordinal)
                && !(allowsUnicode && !char.IsAscii(character))) return false;
            if (escape) index += 2;
        }
        return true;
    }

    /// Appends `part` as spelled when it holds only `allowed` characters and
    /// escapes, or else with each other character, `%` included, escaped.
    private static void AppendHeld(StringBuilder route, string part, string allowed) {
        if (Holds(part, allowed)) route.Append(part);
        else AppendEscaped(route, part.Replace("%", "%25", StringComparison.Ordinal), allowed);
    }

    /// `text` with its escapes decoded as UTF-8, or null when one starts no
    /// escape or the bytes they spell are not UTF-8. Text without escapes is
    /// itself.
    private static string? Decoded(string text) {
        if (!text.Contains('%', StringComparison.Ordinal)) return text;
        // UTF-16 takes at most three UTF-8 bytes a unit.
        byte[]? rented = null;
        Span<byte> bytes = text.Length <= 256 ? stackalloc byte[text.Length * 3] : (rented = ArrayPool<byte>.Shared.Rent(text.Length * 3));
        try {
            int length = 0;
            int run = 0;
            for (int index = text.IndexOf('%', StringComparison.Ordinal); index >= 0; index = text.IndexOf('%', run)) {
                length += Encoding.UTF8.GetBytes(text.AsSpan(run, index - run), bytes[length..]);
                if (index + 2 >= text.Length || !byte.TryParse(text.AsSpan(index + 1, 2), NumberStyles.AllowHexSpecifier,
                    CultureInfo.InvariantCulture, out byte value)) return null;
                bytes[length++] = value;
                run = index + 3;
            }
            length += Encoding.UTF8.GetBytes(text.AsSpan(run), bytes[length..]);
            return StrictUtf8.GetString(bytes[..length]);
        } catch (DecoderFallbackException) {
            return null;
        } finally {
            if (rented is not null) ArrayPool<byte>.Shared.Return(rented);
        }
    }

    #endregion

    #region Actions - Escaping

    /// Where the path of `spelling` starts: after its scheme and its
    /// authority, or at its start when it names no scheme.
    private static int PathStart(string spelling) {
        int colon = SchemeEnd(spelling);
        if (colon <= 0) return 0;
        int start = colon + 1;
        if (string.CompareOrdinal(spelling, start, "//", 0, 2) != 0) return start;
        int end = spelling.IndexOfAny(['/', '?', '#'], start + 2);
        return end < 0 ? spelling.Length : end;
    }

    /// Where the scheme `spelling` starts with ends, at its `:`, or -1 when
    /// it starts with none.
    private static int SchemeEnd(string spelling) {
        int colon = spelling.IndexOf(':', StringComparison.Ordinal);
        if (colon <= 0 || !char.IsAsciiLetter(spelling[0])) return -1;
        for (int index = 1; index < colon; index++)
            if (!char.IsAsciiLetterOrDigit(spelling[index]) && spelling[index] is not ('+' or '-' or '.')) return -1;
        return colon;
    }

    /// Appends `part` with each character outside letters, digits and
    /// `allowed` escaped as UTF-8, keeping each escape it spells.
    private static void AppendEscaped(StringBuilder escaped, string part, string allowed) {
        for (int index = 0; index < part.Length; index++) {
            char character = part[index];
            if (character == '%' && index + 2 < part.Length && char.IsAsciiHexDigit(part[index + 1]) && char.IsAsciiHexDigit(part[index + 2])) {
                escaped.Append(part, index, 3);
                index += 2;
            } else if (char.IsAsciiLetterOrDigit(character) || allowed.Contains(character, StringComparison.Ordinal)) {
                escaped.Append(character);
            } else {
                int length = char.IsHighSurrogate(character) && index + 1 < part.Length && char.IsLowSurrogate(part[index + 1]) ? 2 : 1;
                foreach (byte value in Encoding.UTF8.GetBytes(part.Substring(index, length)))
                    escaped.Append('%').Append(Hex[value >> 4]).Append(Hex[value & 0xF]);
                index += length - 1;
            }
        }
    }

    #endregion
}
