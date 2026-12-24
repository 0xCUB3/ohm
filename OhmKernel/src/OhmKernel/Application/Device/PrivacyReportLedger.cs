using System.Collections.Immutable;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

#region Types

/// One UTC day in one browsing profile, counted from the Unix epoch.
internal readonly record struct PrivacyReportDay(Guid ProfileId, int Day);

/// A website and a tracker blocked on it, each by its registrable domain.
internal readonly record struct PrivacyReportPair(string Website, string Tracker);

#endregion

/// What Ohm blocked over the last 30 days: how many requests for each tracker
/// on each website, by profile and day. It holds domains and counts alone,
/// never an address, and no more precise a time than the day. Not
/// thread-safe: the device lock guards it.
internal sealed class PrivacyReportLedger {
    #region Static Variables

    /// The days the report covers, today included.
    public const int CoveredDays = 30;

    /// The most website and tracker pairs a day keeps.
    private const int MaximumPairs = 5_000;

    /// How long new counts may wait to be saved, since a page that loads
    /// reports several times a second.
    private static readonly TimeSpan SavingInterval = TimeSpan.FromSeconds(10);

    #endregion

    #region Variables

    private DateTimeOffset savedAt;

    /// The pairs of each day, replaced only when they change.
    public ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>> Days { get; private set; } =
        ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>>.Empty;

    /// Whether counts were added that wait to be saved.
    public bool IsUnsaved { get; private set; }

    #endregion

    #region Actions - Counting

    /// Takes the device store's days at launch.
    public void Restore(ImmutableDictionary<PrivacyReportDay, ImmutableDictionary<PrivacyReportPair, int>> kept) => Days = kept;

    /// Counts the `requests` blocked for each domain on `website` in
    /// `profileId`, and drops the days the report no longer covers. Answers
    /// whether the counts should be saved now.
    public bool Record(Guid profileId, string website, IReadOnlyDictionary<string, int> requests, DateTimeOffset now) {
        var today = new PrivacyReportDay(profileId, DayOf(now));
        var pairs = Days.GetValueOrDefault(today, ImmutableDictionary<PrivacyReportPair, int>.Empty).ToBuilder();
        foreach (var (tracker, count) in requests) {
            var pair = new PrivacyReportPair(website, tracker);
            if (pairs.TryGetValue(pair, out int counted)) pairs[pair] = (int)Math.Min((long)counted + count, int.MaxValue);
            else if (pairs.Count < MaximumPairs) pairs[pair] = count;
        }
        Days = Days.SetItem(today, pairs.ToImmutable());
        Forget(day => day.Day <= today.Day - CoveredDays);
        IsUnsaved = true;
        if (now - savedAt < SavingInterval && now >= savedAt) return false;
        savedAt = now;
        IsUnsaved = false;
        return true;
    }

    /// Forgets the days `forgets` names, and says whether it held any.
    public bool Forget(Func<PrivacyReportDay, bool> forgets) {
        var kept = Days.RemoveRange(Days.Keys.Where(forgets));
        if (kept.Count == Days.Count) return false;
        Days = kept;
        return true;
    }

    /// Forgets `website` in `profiles`, and says whether it held it.
    public bool Forget(IReadOnlyCollection<Guid> profiles, string website) {
        var previous = Days;
        foreach (var (day, pairs) in previous) {
            if (!profiles.Contains(day.ProfileId)) continue;
            var kept = pairs.RemoveRange(pairs.Keys.Where(pair => pair.Website == website));
            if (kept.Count < pairs.Count) Days = Days.SetItem(day, kept);
        }
        return !ReferenceEquals(previous, Days);
    }

    #endregion

    #region Actions - Report

    /// The report of `profileId` at `now`, where `visited` are the websites
    /// its history holds since the report began.
    public PrivacyReport Report(Guid profileId, IEnumerable<string> visited, DateTimeOffset now) {
        int first = DayOf(now) - CoveredDays + 1;
        var pairs = Days.Where(day => day.Key.ProfileId == profileId && day.Key.Day >= first).SelectMany(day => day.Value).ToArray();
        var websites = Entries(pairs, pair => pair.Website, pair => pair.Tracker);
        int seen = visited.Concat(websites.Select(website => website.Domain)).Distinct().Count();
        return new(Sum(pairs), seen == 0 ? 0 : (int)Math.Round(100.0 * websites.Count / seen), websites,
            Entries(pairs, pair => pair.Tracker, pair => pair.Website));
    }

    /// The day `time` falls on.
    public static int DayOf(DateTimeOffset time) => (int)Math.Floor((time - DateTimeOffset.UnixEpoch).TotalDays);

    private static List<PrivacyReportEntry> Entries(IEnumerable<KeyValuePair<PrivacyReportPair, int>> pairs,
        Func<PrivacyReportPair, string> domain, Func<PrivacyReportPair, string> related) =>
        [.. pairs.GroupBy(pair => domain(pair.Key)).Select(group => new PrivacyReportEntry(group.Key,
                [.. group.GroupBy(pair => related(pair.Key)).OrderByDescending(Sum).ThenBy(other => other.Key, StringComparer.Ordinal)
                    .Select(other => other.Key)], Sum(group)))
            .OrderByDescending(entry => entry.Related.Count).ThenByDescending(entry => entry.Requests)
            .ThenBy(entry => entry.Domain, StringComparer.Ordinal)];

    private static int Sum(IEnumerable<KeyValuePair<PrivacyReportPair, int>> pairs) =>
        (int)Math.Min(pairs.Sum(pair => (long)pair.Value), int.MaxValue);

    #endregion
}
