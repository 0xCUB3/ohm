using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Ad blocking on this device, which holds for every page in every Space:
/// whether it blocks, which filter lists it subscribes to against what they
/// start as, and the sites where it blocks nothing. The device store keeps the
/// person's choices and the sites turned off from a persistent Space; a site turned off from any other Space, such as a private
/// one, lasts as long as the process.
internal sealed partial class Device {
    #region Static Variables

    /// The most filter lists the person may add.
    public const int MaximumCustomFilterLists = ContentBlockingLedger.MaximumCustomFilterLists;
    /// The longest address a custom filter list may have.
    public const int MaximumFilterListAddressLength = ContentBlockingLedger.MaximumFilterListAddressLength;
    /// The longest the person's own filters may be.
    public const int MaximumCustomFiltersBytes = ContentBlockingLedger.MaximumCustomFiltersBytes;

    #endregion

    #region Variables

    private readonly ContentBlockingLedger contentBlocking = new();

    /// What the person chose for filtering.
    internal FilterPreferences FilterChoices {
        get {
            bool blocks = BlocksContent;
            lock (gate) return contentBlocking.Preferences(blocks, links.CleansCopiedLinks);
        }
    }

    /// Whether Ohm blocks ads and trackers. Until the person chooses, a device
    /// whose persistent Spaces all had blocking off, from when each Space chose
    /// for itself, does not, and any other does; that first answer is kept
    /// once the persistent session is attached. Called without the device
    /// lock, since it reads the session.
    internal bool BlocksContent {
        get {
            lock (gate)
                if (contentBlocking.BlocksContent is { } chosen) return chosen;
            if (Persistent() is not (_, var authority)) return true;
            bool blocks = FirstBlocks(authority);
            lock (gate) {
                if (contentBlocking.AdoptIfUnset(blocks)) storage?.EnqueueDevice(Records());
                return contentBlocking.BlocksContent!.Value;
            }
        }
    }

    /// Every site where Ohm blocks nothing.
    internal IReadOnlyList<SiteContentBlocking> BlockingSites {
        get {
            lock (gate) return contentBlocking.BlockingSites;
        }
    }

    #endregion

    #region Actions - Filter lists

    /// Whether the persistent session, now attached, has a device that never
    /// chose block nothing, where the core answered that it blocks before.
    internal bool OpeningChangesContentBlocking() {
        lock (gate)
            if (contentBlocking.BlocksContent is not null) return false;
        return Persistent() is (_, var authority) && !FirstBlocks(authority);
    }

    /// Turns blocking on or off, and leaves the lists as they are. Answers
    /// whether that changed anything.
    internal bool SetBlocksContent(bool blocks) {
        bool current = BlocksContent;
        return UpdateContentBlocking(ledger => ledger.SetBlocksContent(blocks, current));
    }

    /// Turns each of `lists` on or off, which `startsOn` says how it starts.
    /// Answers whether that changed anything.
    internal bool ChooseFilterLists(IEnumerable<(FilterList List, bool IsOn)> lists, Func<FilterList, bool> startsOn) =>
        UpdateContentBlocking(ledger => lists.Aggregate(false, (changed, choice) =>
            ledger.ChooseFilterList(choice.List, choice.IsOn, startsOn(choice.List)) | changed));

    /// Every catalog list as it starts. Answers whether that changed anything.
    internal bool ResetFilterLists() => UpdateContentBlocking(ledger => ledger.ResetFilterLists());

    /// Updates the lists as often as `schedule` says. Answers whether that
    /// changed anything.
    internal bool SetFilterSchedule(FilterUpdateSchedule schedule) => UpdateContentBlocking(ledger => ledger.SetSchedule(schedule));

    /// Lets the list `id` update by itself, or keeps it as it is. Answers
    /// whether that changed anything.
    internal bool SetFilterListUpdates(Guid id, bool updates) => UpdateContentBlocking(ledger => ledger.SetUpdates(id, updates));

    /// Applies the list `id` on the websites `scope` says alone. Answers whether
    /// that changed anything.
    internal bool SetFilterListScope(Guid id, FilterListScope scope) => UpdateContentBlocking(ledger => ledger.SetScope(id, scope));

    /// Calls the list the person added as `id` what they do, and lists it in
    /// `group`. Answers whether that changed anything.
    internal bool DescribeCustomFilterList(Guid id, string? name, string? summary, FilterListGroup group) =>
        UpdateContentBlocking(ledger => ledger.DescribeCustomFilterList(id, name, summary, group));

    /// Puts the choices `backup` holds in place of the person's. Refused, and
    /// nothing changed, when it holds more than the device keeps.
    internal void Restore(FilterBackup backup, Func<FilterList, bool> startsOn) =>
        UpdateContentBlocking(ledger => ledger.Restore(backup, startsOn));

    /// Whether `url` can be added as a custom filter list now, or the message
    /// Settings shows under the field when it cannot.
    internal CustomFilterListCheck CheckCustomFilterList(string url) {
        ArgumentNullException.ThrowIfNull(url);
        lock (gate) return contentBlocking.CheckCustomFilterList(url);
    }

    /// Adds the list at `url`, or one whose text the filters keep without one,
    /// as `id`, on. Answers whether that changed anything: adding an address
    /// already added changes nothing. Refused for
    /// an address that is not https, so no one on the network can change the
    /// list on its way, or past the most lists kept, which one that `isSynced`
    /// from another device may pass.
    internal bool AddCustomFilterList(Guid id, string? url, bool isSynced = false) =>
        UpdateContentBlocking(ledger => ledger.AddCustomFilterList(id, url, isSynced));

    /// Removes the list the person added as `id`. Answers whether it was there.
    internal bool RemoveCustomFilterList(Guid id) => UpdateContentBlocking(ledger => ledger.RemoveCustomFilterList(id));

    /// Turns the list the person added as `id` on or off. Answers whether that
    /// changed anything.
    internal bool ChooseCustomFilterList(Guid id, bool isOn) =>
        UpdateContentBlocking(ledger => ledger.ChooseCustomFilterList(id, isOn));

    /// Replaces the person's own filters. Answers whether that changed
    /// anything. Refused for filters longer than the core keeps.
    internal bool SetCustomFilters(string text) {
        ArgumentNullException.ThrowIfNull(text);
        return UpdateContentBlocking(ledger => ledger.SetCustomFilters(text));
    }

    /// Removes the lines of the person's filters that `matches`, answering
    /// whether any went.
    internal bool RemoveCustomFilters(Func<string, bool> matches) {
        ArgumentNullException.ThrowIfNull(matches);
        return UpdateContentBlocking(ledger => ledger.RemoveCustomFilters(matches));
    }

    /// Whether a line of the person's filters `matches`.
    internal bool HoldsCustomFilter(Func<string, bool> matches) {
        ArgumentNullException.ThrowIfNull(matches);
        lock (gate) return contentBlocking.HoldsCustomFilter(matches);
    }

    /// Adds `rule` as its own line of the person's filters, unless a line
    /// already holds it. Refused when the filters would grow longer than the
    /// core keeps.
    internal bool AddCustomFilter(string rule) {
        ArgumentException.ThrowIfNullOrWhiteSpace(rule);
        return UpdateContentBlocking(ledger => ledger.AddCustomFilter(rule));
    }

    private bool UpdateContentBlocking(Func<ContentBlockingLedger, bool> edit) {
        lock (gate) {
            if (!edit(contentBlocking)) return false;
            blockingRevision++;
            storage?.EnqueueDevice(Records());
            return true;
        }
    }

    #endregion

    #region Actions - Sites

    /// The sites turned off from a persistent Space.
    internal IReadOnlyList<SiteContentBlocking> KeptBlockingSites {
        get {
            lock (gate) return contentBlocking.PersistentBlockingSites;
        }
    }

    /// Turns blocking off on `sites` alone, as from `spaceId`.
    internal void ReplaceBlockingSites(Guid spaceId, IReadOnlyList<SiteOrigin> sites, ChangeFeed changes) {
        foreach (var site in KeptBlockingSites)
            if (!sites.Contains(site.Origin)) SetBlocking(site.SpaceId, site.Origin, blocks: true, changes);
        foreach (var site in sites) SetBlocking(spaceId, site, blocks: false, changes);
    }

    /// Blocks, or stops blocking, ads and trackers on `origin` everywhere, from
    /// a page of `spaceId`: turning it off from a Space of the persistent
    /// session keeps the site in the device store, even one another Space
    /// turned off for the process alone, and from any other only for the
    /// process; turning it on again removes the site however it was kept,
    /// whichever Space asks. Refused for an origin that is not valid, or for
    /// turning it off from a locked Space.
    internal void SetBlocking(Guid spaceId, SiteOrigin origin, bool blocks, ChangeFeed changes) {
        ArgumentNullException.ThrowIfNull(origin);
        ArgumentNullException.ThrowIfNull(changes);
        if (!origin.IsValid) throw new Rejected(new InvalidSiteOrigin(origin));
        var (keeps, locked) = ChoiceScope(spaceId);
        if (locked && !blocks) throw new Rejected(new SpaceLocked(spaceId));
        lock (gate) {
            var (changed, storesChange) = contentBlocking.SetBlocking(spaceId, origin, blocks, keeps);
            if (!changed) return;
            if (storesChange) blockingRevision++;
            if (storesChange) storage?.EnqueueDevice(Records());
            changes.Publish(new SiteContentBlockingChanged(contentBlocking.BlockingSites));
        }
    }

    /// Forgets the sites a deleted Space turned blocking off for that only the
    /// process kept. A site turned off from a persistent Space holds
    /// everywhere, so it outlives that Space.
    public void ForgetBlockingSites(Guid spaceId, ChangeFeed changes) {
        ArgumentNullException.ThrowIfNull(changes);
        lock (gate) {
            if (!contentBlocking.ForgetPassingSites(spaceId)) return;
            changes.Publish(new SiteContentBlockingChanged(contentBlocking.BlockingSites));
        }
    }

    /// Whether a page showing `origin` blocks ads and trackers, in any Space:
    /// the device blocks, and blocking is not off for the site. Called without the device lock, since it reads the session.
    internal bool Blocks(SiteOrigin? origin) {
        if (!BlocksContent) return false;
        if (origin is null) return true;
        lock (gate) return !contentBlocking.IsExempt(origin);
    }

    /// Whether a device that never chose starts blocking: unless every Space
    /// of the persistent session had blocking off.
    private static bool FirstBlocks(NativeSessionAuthority persistent) {
        var spaces = persistent.Current.Spaces;
        return spaces.Count == 0 || spaces.Any(space => space.Settings.BrowsingPreferences.ContentBlocking.BlocksContent);
    }

    /// Takes the device store's choices and sites at launch.
    private void RestoreContentBlocking(DeviceRecords records) => contentBlocking.Restore(records);

    #endregion
}
