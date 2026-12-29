using System.Runtime.CompilerServices;

using OhmKernel.Contracts;

namespace OhmKernel.Domain;

/// The Space's newest history entries that match, ranked by how well they
/// match and how often and recently their page was visited. One that starts
/// with the text and was used enough may lead. Each names the tabs whose icon
/// it may wear for its site.
internal sealed class HistoryFinder : PaletteFinder {
    #region Types

    private sealed record Place(string Title, string? Address);

    private sealed record Ranking(Guid SpaceId, IReadOnlyList<TabState> Tabs, IReadOnlyList<ArchivedTabState> Archive,
        PaletteMemory Memory, bool Learns, string Text, DateTimeOffset At, IReadOnlyList<PaletteCandidate> Rows);

    #endregion

    #region Static Variables

    /// The newest history entries a query ranks.
    public const int Scan = 1_500;

    /// A search can copy the group's history list. Its immutable entries still
    /// identify the same places across queries and visits.
    private static readonly ConditionalWeakTable<HistoryEntryState, Place> Places = [];

    /// Keep just the latest local ranking for an immutable index while suggestions arrive.
    private static readonly ConditionalWeakTable<AddressIndex, Ranking> Rankings = [];

    #endregion

    #region Variables

    protected override IReadOnlyList<PaletteSignal> Signals => [PaletteSignal.Learned, PaletteSignal.Usage, PaletteSignal.Match];

    protected override bool MayLead => true;

    #endregion

    #region Actions - Finding

    internal override IEnumerable<PaletteCandidate> Find(PaletteContext context, PaletteSource source, PaletteQuery query,
        PaletteRankingInput question, bool narrowed) {
        if (context.Space is not { } space || space.History.Count == 0) return [];
        bool reusable = !context.IsPrivate && !narrowed && context.Suggests && space.Tabs.Count > 0
            && context.Preferences.Offers(PaletteSource.Suggestions);
        if (reusable && question.Remote.Count > 0 && Rankings.TryGetValue(context.History!, out var local)
            && local.SpaceId == space.Id && local.Text == question.Text && local.Learns == context.Preferences.LearnsChoices
            && ReferenceEquals(local.Archive, space.ArchivedTabs) && ReferenceEquals(local.Memory.Places, context.Memory.Places)
            && ReferenceEquals(local.Memory.Choices, context.Memory.Choices) && context.Now >= local.At
            && context.Now - local.At <= TimeSpan.FromSeconds(5)
            && ReferenceEquals(local.Tabs, space.Tabs)) return local.Rows;

        var rows = Rank(context, source, query, space.History);
        if (!reusable || question.Remote.Count > 0) return rows;
        var ranked = rows.ToArray();
        Rankings.AddOrUpdate(context.History!, new(space.Id, space.Tabs, space.ArchivedTabs, context.Memory,
            context.Preferences.LearnsChoices, question.Text, context.Now, ranked));
        return ranked;
    }

    private IEnumerable<PaletteCandidate> Rank(PaletteContext context, PaletteSource source, PaletteQuery query,
        IReadOnlyList<HistoryEntryState> history) {
        foreach (var entry in history.Take(Scan)) {
            var place = Places.GetValue(entry, static item => new(
                item.Title.Length > 0 ? item.Title : PaletteContext.Host(item.Url) ?? item.Url, PaletteMemory.Place(item.Url)));
            if (PaletteContext.Match(query, place.Title, place.Address ?? "") is not { } match) continue;
            var row = PaletteRow.Of(PaletteRowKind.History, place.Title, entry.Url, subject: entry.Id, address: entry.Url)
                with { IconTabIds = context.IconTabs(entry.Url) };
            var evidence = new PaletteEvidence(match.Score, match.Prefixes, match.PrefixesTitle, false,
                context.Memory.Frecency(entry.Url, entry, context.Now), null, false, false, context.Learned(query, row));
            yield return Scored(context, source, row, evidence, place.Address, Matching(evidence));
        }
    }

    #endregion
}
