using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The extension ID a store listing or one of its subpages names.
public sealed record StoreListingExtension(string Address) : StandaloneQuery<StoreListingMatch> {
    #region Static Variables

    private const string StoreHost = "chromewebstore.google.com";
    private const string ListingDirectory = "detail";

    #endregion

    #region Actions - Answering

    /// Reads the same listing positions as the native Apple listing parser.
    internal override StoreListingMatch Answer(StandaloneContext context) => new(ExtensionId: Recognize());

    /// Reads the answer for the page panel in the same core turn.
    internal string? Recognize() {
        if (!Uri.TryCreate(Address, UriKind.Absolute, out var url)
            || WebScheme.Named(url.Scheme)?.IsSecure != true
            || !url.IsDefaultPort
            || !string.Equals(url.Host, StoreHost, StringComparison.OrdinalIgnoreCase)) return null;
        var parts = url.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(Uri.UnescapeDataString).ToArray();
        if (parts.Length < 2 || !string.Equals(parts[0], ListingDirectory, StringComparison.Ordinal)) return null;
        if (parts.Length > 2 && IsExtensionId(parts[2])) return parts[2];
        return IsExtensionId(parts[1]) ? parts[1] : null;
    }

    /// An extension's canonical lowercase identifier.
    private static bool IsExtensionId(string candidate) =>
        candidate.Length == 32 && candidate.All(letter => letter is >= 'a' and <= 'p');

    #endregion
}
