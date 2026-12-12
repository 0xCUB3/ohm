using OhmKernel.Contracts;

namespace OhmKernel.Domain;

public sealed partial class Palette {
    #region Actions - Suggestions

    /// Ranks with the reply only when the palette would request that exact address now.
    internal PaletteAnswer Answer(PaletteRankingInput question, PaletteRemoteReply? reply) {
        if (reply is null || question.Scope is not null) return Answer(question);
        string? expected = question.Provider is { } entered
            ? context.Catalog.Named(entered.Name) is { } provider
                ? ProviderSuggestionAddress(provider, new PaletteQuery(question.Text).Text) : null
            : SuggestionAddress(question.Text);
        return Answer(string.Equals(expected, reply.Address, StringComparison.Ordinal) && expected is not null
            ? question with { Remote = reply.Suggestions } : question);
    }

    #endregion
}
