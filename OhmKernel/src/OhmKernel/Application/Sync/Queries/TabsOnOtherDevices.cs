using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The tabs open on the person's other devices, in the Spaces this one shows.
/// A device nobody used for two weeks drops out until it is used again; its
/// tabs stay open there. Refused as a `CloudSyncIntent` is, with
/// `NoStoredSession` or `StoredSessionClosed`.
public sealed record TabsOnOtherDevices : Query<DeviceTabsList> {
    #region Static Variables

    /// How long a device goes unused before it drops out.
    private static readonly TimeSpan Quiet = TimeSpan.FromDays(14);

    #endregion

    #region Variables

    /// It reads the journal, which keeps a lock of its own.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override DeviceTabsList Answer(OhmApp app) {
        var session = app.StoredSyncSession();
        var spaces = session.Current.StayingSpaces.Where(space => !space.Settings.RequiresAuthentication).Select(space => space.Id).ToHashSet();
        var since = app.Clock.Now - Quiet;
        return new([.. session.SyncedJournal().Journal.TabsElsewhere(spaces).Where(tab => tab.Url is not null).GroupBy(tab => tab.OpenOn!.Id)
            .Select(tabs => tabs.OrderByDescending(tab => tab.LastActivatedAt.ReferenceSeconds).ToArray())
            .Where(tabs => tabs.Any(tab => tab.LastUsedAt.Moment > since)).OrderByDescending(tabs => tabs[0].LastActivatedAt.ReferenceSeconds)
            .Select(tabs => new DeviceTabs(tabs[0].OpenOn!, [.. tabs.Select(tab => new TabElsewhere(tab.Id, tab.SpaceId,
                string.IsNullOrWhiteSpace(tab.CustomTitle) ? tab.Title : tab.CustomTitle, tab.Url!.Value.Text, tab.LastActivatedAt.Moment))]))]);
    }

    #endregion
}
