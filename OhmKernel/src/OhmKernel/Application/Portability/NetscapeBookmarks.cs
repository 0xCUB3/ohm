using System.Net;
using System.Text;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// In a Netscape bookmark file each H3 names the following DL. The outer
/// list has no heading, and DT and P need no closing tag.
internal static class NetscapeBookmarks {
    #region Actions - Reading

    public static void Read(byte[] contents, DateTimeOffset importedAt, BookmarkDraft draft) {
        ArgumentNullException.ThrowIfNull(draft);
        ReadOnlySpan<char> html = Encoding.UTF8.GetString(contents);
        Stack<Guid?> parents = [];
        string? heading = null;
        bool recognized = html.Contains("<!DOCTYPE NETSCAPE-Bookmark-file-1>", StringComparison.OrdinalIgnoreCase);
        int skipped = 0;
        while (html.IndexOf('<') is >= 0 and var start) {
            html = html[(start + 1)..];
            if (html.StartsWith("!--", StringComparison.Ordinal)) {
                int end = html.IndexOf("-->", StringComparison.Ordinal);
                if (end < 0) break;
                html = html[(end + 3)..];
                continue;
            }
            int close = html.IndexOf('>');
            if (close < 0) break;
            var tag = html[..close].Trim();
            html = html[(close + 1)..];
            var name = Word(ref tag);
            if (name.Equals("/DL", StringComparison.OrdinalIgnoreCase)) {
                if (skipped > 0) skipped--;
                else parents.TryPop(out _);
                heading = null;
                continue;
            }
            if (name.Equals("DL", StringComparison.OrdinalIgnoreCase)) {
                recognized = true;
                if (skipped > 0) {
                    skipped++;
                    continue;
                }
                if (heading is not null) {
                    var folder = draft.AppendFolder(heading, parents.FirstOrDefault(), parents.Count);
                    if (folder.HasValue) parents.Push(folder);
                    else skipped++;
                    heading = null;
                }
                continue;
            }
            if (skipped > 0) continue;
            if (name.Equals("H3", StringComparison.OrdinalIgnoreCase)) heading = Title(html);
            if (name.Equals("A", StringComparison.OrdinalIgnoreCase) && recognized)
                AppendLink(tag, Title(html), parents.FirstOrDefault(), importedAt, draft);
        }
        if (!recognized) throw new Rejected(new BookmarksUnrecognized());
    }

    private static string Title(ReadOnlySpan<char> html) {
        int end = html.IndexOf('<');
        return WebUtility.HtmlDecode((end < 0 ? html : html[..end]).ToString());
    }

    private static void AppendLink(ReadOnlySpan<char> attributes, string title, Guid? parent, DateTimeOffset importedAt,
        BookmarkDraft draft) {
        string? url = null;
        DateTimeOffset? added = null;
        while (!attributes.IsEmpty) {
            var name = Word(ref attributes);
            if (attributes.IsEmpty || attributes[0] != '=') continue;
            attributes = attributes[1..].TrimStart();
            if (attributes.IsEmpty) break;
            char quote = attributes[0];
            int start = quote is '"' or '\'' ? 1 : 0;
            attributes = attributes[start..];
            int end = start == 0 ? attributes.IndexOfAny(" \t\r\n") : attributes.IndexOf(quote);
            var value = end < 0 ? attributes : attributes[..end];
            attributes = end < 0 ? [] : attributes[(end + 1)..].TrimStart();
            if (name.Equals("HREF", StringComparison.OrdinalIgnoreCase)) url = WebUtility.HtmlDecode(value.ToString());
            if (name.Equals("ADD_DATE", StringComparison.OrdinalIgnoreCase)
                && ImportJson.SpelledNumber(value.ToString()) is > 0 and var seconds)
                added = ImportDate.FromUnixSeconds(seconds);
        }
        if (url is not null) draft.AppendBookmark(title, url, parent, added ?? importedAt);
    }

    private static ReadOnlySpan<char> Word(ref ReadOnlySpan<char> text) {
        int end = text.IndexOfAny("= \t\r\n");
        var word = end < 0 ? text : text[..end];
        text = end < 0 ? [] : text[end..].TrimStart();
        return word;
    }

    #endregion
}
