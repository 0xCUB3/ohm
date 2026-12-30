using OhmKernel.Contracts;

namespace OhmKernel.Domain;

public sealed partial class Palette {
    #region Variables

    /// Whether ranking uses the command catalog's search terms in addition to its titles.
    internal bool SearchesCommandTerms {
        init => context.SearchesCommandTerms = value;
    }

    #endregion

    #region Actions - Frame

    /// Runs the shared ranker once and projects its capped rows and field offers.
    internal PaletteFrame Frame(PaletteOrigin origin, DevicePlatform platform, PaletteRankingInput question, PaletteRemoteReply? remote) {
        var answer = Answer(question, remote);
        string text = answer.Entry?.Text ?? question.Text;
        var rows = new PaletteProjection(origin, platform, context, text);
        PaletteMove? entry = answer.Entry?.Provider is { } provider ? PaletteProjection.Enter(provider, text)
            : answer.Entry?.Scope is { } scope ? PaletteProjection.Enter(scope, text) : null;
        return new(rows.Groups(answer.Groups), Continuation(answer.Completion), TabChoices(answer),
            [.. answer.MatchingProviders.Select(PaletteProjection.Chip)],
            entry, answer.SuggestionAddress, PaletteProjection.Field(answer.Entry?.Provider ?? question.Provider,
                answer.Entry?.Scope ?? question.Scope));
    }

    /// Builds the three Tab moves using the shared ranker's offers.
    private PaletteTabChoices TabChoices(PaletteAnswer answer) {
        var next = new PaletteNextMove();
        PaletteMove? typed = answer.OfferedSearch?.Typed is { } named ? PaletteProjection.Enter(named, "") : null;
        PaletteMove? completed = answer.OfferedSearch?.Completed is { } site ? PaletteProjection.Enter(site, "") : null;
        return new(completed ?? typed ?? new PaletteAcceptMove(),
            typed ?? (answer.OfferedScope is { } scope ? PaletteProjection.Enter(scope, "") : next), next);
    }

    /// Attaches the scheme and host boundary in UTF-16, as the platform editor uses it.
    private static AddressContinuation? Continuation(AddressCompletion? completion) {
        if (completion is null) return null;
        string shown = completion.Typed + completion.Suffix;
        int host = shown.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ? "https://".Length
            : shown.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ? "http://".Length : 0;
        int path = shown.IndexOf('/', host);
        return new(completion, path < 0 ? shown.Length : path);
    }

    #endregion
}
