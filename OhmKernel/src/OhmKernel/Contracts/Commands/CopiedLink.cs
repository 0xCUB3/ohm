using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// An address as Ohm hands it to another app (the clipboard, a share sheet,
/// Markdown, or a QR code). Only the core produces one, after running Super
/// Copy's tracking-parameter cleaning (`LinkToCopy`) and escaping Markdown
/// (`BrowserCopiedLink.markdown(title:)`), so no platform can bypass Super
/// Copy or escape Markdown on its own.
[NormalizedOnConstruction]
public sealed record CopiedLink(string CleanedUrl, string Markdown) {
    #region Actions - Formatting

    /// Cleans `url` through Super Copy (`LinkToCopy`) in `app` and formats its
    /// Markdown with optional `title`.
    internal static CopiedLink FromUrl(OhmApp app, string url, string? title) =>
        Of(new LinkToCopy(url).Answer(app), title);

    /// A `CopiedLink` from an already-cleaned address and optional page or tab
    /// `title`, with Markdown escaped as on the Mac.
    internal static CopiedLink Of(string cleanedUrl, string? title) => new(cleanedUrl, FormatMarkdown(cleanedUrl, title));

    /// Formats `cleanedUrl` as Markdown labelled `title`, or its host when the
    /// title is blank. Backslashes and brackets in the label and parentheses
    /// in the destination are escaped, matching `BrowserCopiedLink.markdown(title:)`.
    internal static string FormatMarkdown(string cleanedUrl, string? title) {
        string trimmed = title?.Trim() ?? "";
        string label = trimmed.Length > 0 ? trimmed : HostOf(cleanedUrl) ?? cleanedUrl;
        string escapedLabel = label
            .Replace("\\", "\\\\", StringComparison.Ordinal)
            .Replace("[", "\\[", StringComparison.Ordinal)
            .Replace("]", "\\]", StringComparison.Ordinal);
        string destination = cleanedUrl
            .Replace("(", "\\(", StringComparison.Ordinal)
            .Replace(")", "\\)", StringComparison.Ordinal);
        return $"[{escapedLabel}]({destination})";
    }

    private static string? HostOf(string url) =>
        Uri.TryCreate(url, UriKind.Absolute, out var uri) && !string.IsNullOrEmpty(uri.DnsSafeHost) ? uri.DnsSafeHost : null;

    #endregion
}
