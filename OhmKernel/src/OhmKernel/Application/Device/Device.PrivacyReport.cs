using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What Ohm blocked over the last 30 days in each profile the persistent
/// session browses with. It tells which websites the person visited, so it
/// goes as their history does: when they clear it, when a Space's retention
/// outlives it, and with the profile a deleted Space erases. Nothing is
/// recorded for a private or any other memory-only session.
internal sealed partial class Device {
    #region Variables

    private readonly PrivacyReportLedger privacyReport = new();

    #endregion

    #region Actions - Privacy report

    /// Counts the `requests` blocked for each domain of the document `page`
    /// shows. Called without the device lock, since it reads the sessions.
    internal void RecordBlocked(Page page, IReadOnlyDictionary<string, int> requests, DateTimeOffset now) {
        if (requests.Count == 0 || page.DocumentAddress is not { } address || new WebAddress(address).Website is not { } website
            || !ChoiceScope(page.SpaceId).Keeps) return;
        lock (gate)
            if (privacyReport.Record(page.ProfileId, website, requests, now)) storage?.EnqueueDevice(Records());
    }

    /// The report of the profile `space` browses with.
    internal PrivacyReport PrivacyReport(SpaceState space, DateTimeOffset now) {
        var since = now - TimeSpan.FromDays(PrivacyReportLedger.CoveredDays);
        var visited = space.History.Where(entry => entry.LastVisitedAt >= since)
            .Select(entry => new WebAddress(entry.Url).Website).OfType<string>();
        lock (gate) return privacyReport.Report(space.ProfileId, visited, now);
    }

    /// Forgets what was blocked in `profiles` from the day of `since` on, or
    /// at any time when null.
    internal void ForgetPrivacyReport(IReadOnlyCollection<Guid> profiles, DateTimeOffset? since, bool enqueue = true) {
        int first = since is { } time ? PrivacyReportLedger.DayOf(time) : int.MinValue;
        ForgetPrivacyReport(ledger => ledger.Forget(day => day.Day >= first && profiles.Contains(day.ProfileId)), enqueue);
    }

    /// Forgets what was blocked on `website` in `profiles`.
    internal void ForgetPrivacyReport(IReadOnlyCollection<Guid> profiles, string website) =>
        ForgetPrivacyReport(ledger => ledger.Forget(profiles, website));

    /// Forgets the days older at `now` than each Space keeps its history.
    internal void ExpirePrivacyReport(IEnumerable<SpaceState> spaces, DateTimeOffset now) {
        var first = spaces.GroupBy(space => space.ProfileId).ToDictionary(profile => profile.Key, profile => profile.Min(space =>
            space.Settings.BrowsingPreferences.DataRetention.History.Lifetime is { } kept
                ? PrivacyReportLedger.DayOf(now - kept) : int.MinValue));
        ForgetPrivacyReport(ledger => ledger.Forget(day => first.TryGetValue(day.ProfileId, out int kept) && day.Day < kept));
    }

    private void ForgetPrivacyReport(Func<PrivacyReportLedger, bool> forget, bool enqueue = true) {
        lock (gate)
            if (forget(privacyReport) && enqueue) storage?.EnqueueDevice(Records());
    }

    #endregion
}
