using System.Globalization;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// The masked description of a card. The nickname stays in the native Settings panel.
internal sealed record SavedCard(Guid Id, long Revision, string Nickname, string Network, string LastFour,
    int ExpiryMonth, int ExpiryYear) {
    #region Variables

    internal string Title => string.IsNullOrWhiteSpace(Nickname) ? Network : Nickname;
    internal string Expiry => FormattableString.Invariant($"{ExpiryMonth:00}/{ExpiryYear % 100:00}");
    internal string Masked => $"•••• {LastFour}";
    internal string Detail => $"{Network} · {Masked} · {Expiry}";

    #endregion

    #region Actions - Presentation

    internal static SavedCard Describe(CardRecord card, long revision) {
        var number = CardNumber.Read(card.Number);
        return new(card.Id, revision, card.Nickname, number?.Network.DisplayName ?? CardNetwork.Unknown.DisplayName,
            number?.LastFour ?? "", card.ExpiryMonth, card.ExpiryYear);
    }

    internal bool Matches(IReadOnlyList<string> words) {
        string text = $"{Nickname} {Detail}";
        return words.All(word => CultureInfo.CurrentCulture.CompareInfo.IndexOf(text, word,
            CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0);
    }

    #endregion
}
