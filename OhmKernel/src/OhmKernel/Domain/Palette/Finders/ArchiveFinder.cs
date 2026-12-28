using System.Runtime.CompilerServices;

using OhmKernel.Contracts;

namespace OhmKernel.Domain;

/// The Space's archived tabs that match, newest first, below a live tab that
/// matches as well. Activating one reopens it.
internal sealed class ArchiveFinder : PaletteFinder {
    #region Types

    private sealed record Place(string Title, string Address, string Host);

    #endregion

    #region Static Variables

    private static readonly ConditionalWeakTable<ArchivedTabState, Place> Places = [];

    #endregion

    #region Variables

    protected override IReadOnlyList<PaletteSignal> Signals => [PaletteSignal.Match];

    protected override int Bias => -100;

    #endregion

    #region Actions - Finding

    internal override IEnumerable<PaletteCandidate> Find(PaletteContext context, PaletteSource source, PaletteQuery query,
        PaletteRankingInput question, bool narrowed) {
        if (context.Space is not { } space || context.IsPrivate || space.ArchivedTabs.Count == 0) yield break;
        List<(ArchivedTabState Archived, PaletteRow Row, PaletteEvidence Evidence)>? matched = null;
        foreach (var archived in space.ArchivedTabs) {
            var place = Places.GetValue(archived, static item => {
                var tab = item.Tab;
                string? address = tab.SavedAddress ?? tab.Url;
                return new(tab.DisplayTitle, address is null ? "" : PaletteMemory.Place(address) ?? "",
                    PaletteContext.Host(address) ?? "");
            });
            if (PaletteContext.Match(query, place.Title, place.Address) is not { } match) continue;
            var row = PaletteRow.Of(PaletteRowKind.ArchivedTab, place.Title, place.Host, subject: archived.Tab.Id);
            var evidence = new PaletteEvidence(match.Score, match.Prefixes, match.PrefixesTitle, false, 0,
                archived.ArchivedAt, false, false, context.Learned(query, row));
            (matched ??= []).Add((archived, row, evidence));
        }
        if (matched is null) yield break;
        matched.Sort(static (a, b) => b.Archived.ArchivedAt.CompareTo(a.Archived.ArchivedAt));
        foreach (var entry in matched)
            yield return Scored(context, source, entry.Row, entry.Evidence, place: null, Matching(entry.Evidence));
    }

    #endregion
}
