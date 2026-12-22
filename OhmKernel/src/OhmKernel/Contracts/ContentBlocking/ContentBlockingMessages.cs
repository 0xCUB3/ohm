namespace OhmKernel.Contracts;

#region Models

/// A content rule list: the versioned identifier a rule-list store compiles it
/// under, and its WebKit content-rule JSON source.
public sealed record ContentRuleList(string Identifier, string Source);

/// The content rule lists a page that blocks applies, named by the versioned
/// identifiers a rule-list store compiles them under. An identifier changes
/// whenever its rules do, so a store that holds one never compiles it again;
/// `ContentRuleListSource` answers the source of one it lacks.
public sealed record ContentRuleListSet(IReadOnlyList<string> Identifiers) {
    #region Variables

    public IReadOnlyList<string> Identifiers {
        get;
        init => field = [.. value];
    } = [.. Identifiers];

    #endregion

    #region Actions - Equality

    public bool Equals(ContentRuleListSet? other) => other is not null && Identifiers.SequenceEqual(other.Identifiers);

    public override int GetHashCode() => Identifiers.Count == 0 ? 0 : HashCode.Combine(Identifiers.Count, Identifiers[0]);

    #endregion
}

/// A filter list as the settings show it: whether it is on, and when its copy
/// was last brought up to date. `IsFailing` says the last attempt to update it
/// failed; the copy the device has stays in use.
public sealed record FilterListState(FilterList List, bool IsOn, DateTimeOffset? UpdatedAt, bool IsFailing);

/// A download the platform makes for the core, named by `Id`: a filter list,
/// one the person added, or the resources the filter's scriptlets and
/// redirects use. `Url` is where it comes from, and the validators of the copy
/// the device holds make the download a conditional one.
public sealed record FilterDownload(Guid Id, string Url, string? EntityTag, string? LastModified);

/// A filter list the person added by its address, which every Space that
/// blocks applies while it is on.
public sealed record CustomFilterList(Guid Id, string Url, bool IsOn);

/// A list the person added, as the settings show it: what the list calls
/// itself, or its address's host before a download names it, and when its
/// copy was last brought up to date. `IsFailing` says the last attempt to
/// update it failed, and `IsTooLarge` that it brought a list larger, or with
/// more rules, than the core takes.
public sealed record CustomFilterListState(CustomFilterList List, string Title, DateTimeOffset? UpdatedAt, bool IsFailing,
    bool IsTooLarge);

/// Ad blocking as the settings show it: the level Ohm blocks at on every
/// page, and whether the catalog's lists differ from what that level turns on
/// (`IsCustomized`); every catalog list, in `FilterList.All` order; the ones
/// the person added, in the order added; and the person's own filters, in the
/// lists' syntax.
public sealed record FilterLists(ContentBlockingLevel Level, bool IsCustomized, IReadOnlyList<FilterListState> Lists,
    IReadOnlyList<CustomFilterListState> CustomLists, string CustomFilters) {
    #region Variables

    public IReadOnlyList<FilterListState> Lists {
        get;
        init => field = [.. value];
    } = [.. Lists];

    public IReadOnlyList<CustomFilterListState> CustomLists {
        get;
        init => field = [.. value];
    } = [.. CustomLists];

    #endregion

    #region Actions - Equality

    public bool Equals(FilterLists? other) => other is not null && Level == other.Level && IsCustomized == other.IsCustomized
        && Lists.SequenceEqual(other.Lists) && CustomLists.SequenceEqual(other.CustomLists) && CustomFilters == other.CustomFilters;

    public override int GetHashCode() => HashCode.Combine(Level.Name, IsCustomized, Lists.Count, CustomLists.Count,
        CustomFilters.Length);

    #endregion
}

/// A site where Ohm blocks no ads or trackers, in any Space. `SpaceId` names
/// the Space it was turned off from, which decides whether the device keeps
/// it: a private Space's site lasts as long as the process.
public sealed record SiteContentBlocking(Guid SpaceId, SiteOrigin Origin);

/// What an element of a document loads from its address.

/// An element of a document that loads from `Url`, which the content filter
/// may block, leaving the element an empty box.
public sealed record PageResource(PageResourceKind Kind, string Url);

/// The scriptlets a document runs before its own scripts, as one script for
/// each world they run in, empty for none: `Page` in the page's own, where
/// they change what its scripts see, and `Isolated` in one of Ohm's that the
/// page's scripts cannot reach, where they change its elements and storage.
public sealed record DocumentScriptlets(string Page, string Isolated) {
    #region Static Variables

    /// The answer for a document that runs none.
    public static DocumentScriptlets None { get; } = new("", "");

    #endregion
}

/// What a document of a page that blocks hides beyond what its engine blocks
/// itself: style rules, one `selector{display:none!important}` per line; the
/// filter lists' procedural filters and actions for the document, each as the
/// content filter's JSON, which Ohm's cosmetic bridge applies; and the
/// addresses of elements to collapse because the filter blocks what they
/// load. `Blocks` is false for a page that blocks nothing, and the bridge
/// then stops. `Pending` is true while the filter is still compiling: the
/// answer hides nothing yet, and the document asks again.
public sealed record CosmeticFilters(bool Blocks, string Style, IReadOnlyList<string> Procedural, IReadOnlyList<string> Collapse,
    bool Pending = false) {
    #region Static Variables

    /// The answer for a page that blocks nothing.
    public static CosmeticFilters None { get; } = new(false, "", [], []);

    #endregion

    #region Variables

    public IReadOnlyList<string> Procedural {
        get;
        init => field = [.. value];
    } = [.. Procedural];

    public IReadOnlyList<string> Collapse {
        get;
        init => field = [.. value];
    } = [.. Collapse];

    #endregion

    #region Actions - Equality

    public bool Equals(CosmeticFilters? other) => other is not null && Blocks == other.Blocks && Style == other.Style
        && Procedural.SequenceEqual(other.Procedural) && Collapse.SequenceEqual(other.Collapse) && Pending == other.Pending;

    public override int GetHashCode() => HashCode.Combine(Blocks, Style, Procedural.Count, Collapse.Count, Pending);

    #endregion
}

/// The requests the content filter stopped for `Domain`, the registrable
/// domain of the hosts they were for.
public sealed record BlockedTracker(string Domain, int Requests);

/// What the content filter stopped of the document a page shows: how many
/// requests, and for which domains, the most requested first.
public sealed record PageBlocking(int Requests, IReadOnlyList<BlockedTracker> Trackers) {
    #region Static Variables

    /// The answer for a document nothing was stopped of.
    public static PageBlocking None { get; } = new(0, []);

    #endregion

    #region Variables

    public IReadOnlyList<BlockedTracker> Trackers {
        get;
        init => field = [.. value];
    } = [.. Trackers];

    #endregion

    #region Actions - Equality

    public bool Equals(PageBlocking? other) => other is not null && Requests == other.Requests && Trackers.SequenceEqual(other.Trackers);

    public override int GetHashCode() => HashCode.Combine(Requests, Trackers.Count);

    #endregion
}

/// A website in the privacy report with the trackers blocked on it, or a
/// tracker with the websites it was blocked on (`Related`), each by its
/// registrable domain, and how many requests that was.
public sealed record PrivacyReportEntry(string Domain, IReadOnlyList<string> Related, int Requests) {
    #region Variables

    public IReadOnlyList<string> Related {
        get;
        init => field = [.. value];
    } = [.. Related];

    #endregion

    #region Actions - Equality

    public bool Equals(PrivacyReportEntry? other) => other is not null && Domain == other.Domain && Requests == other.Requests
        && Related.SequenceEqual(other.Related);

    public override int GetHashCode() => HashCode.Combine(Domain, Requests, Related.Count);

    #endregion
}

/// What Ohm blocked in a Space's profile over the last 30 days: how many
/// requests, the share of the websites visited that contacted a tracker, in
/// percent, the websites by how many trackers were blocked on them and the
/// trackers by how many websites they were blocked on, the most first.
public sealed record PrivacyReport(int Requests, int ContactedPercent, IReadOnlyList<PrivacyReportEntry> Websites,
    IReadOnlyList<PrivacyReportEntry> Trackers) {
    #region Variables

    public IReadOnlyList<PrivacyReportEntry> Websites {
        get;
        init => field = [.. value];
    } = [.. Websites];

    public IReadOnlyList<PrivacyReportEntry> Trackers {
        get;
        init => field = [.. value];
    } = [.. Trackers];

    #endregion

    #region Actions - Equality

    public bool Equals(PrivacyReport? other) => other is not null && Requests == other.Requests
        && ContactedPercent == other.ContactedPercent && Websites.SequenceEqual(other.Websites) && Trackers.SequenceEqual(other.Trackers);

    public override int GetHashCode() => HashCode.Combine(Requests, ContactedPercent, Websites.Count, Trackers.Count);

    #endregion
}

#endregion

#region Changes

/// The content filter stopped more of the document a page shows, or the page
/// shows a new document.
public sealed record PageBlockingChanged(Guid PageId, PageBlocking Blocking) : Change;

/// Ad blocking changed: its level, a list turned on or off, added, removed or
/// updated, or the person's own filters.
public sealed record FilterListsChanged(FilterLists Lists) : Change;

/// The content rule lists a page that blocks applies changed, after a list
/// was turned on or off or updated. Pages pick them up on their next
/// navigation.
public sealed record ContentRuleListsChanged(ContentRuleListSet Lists) : Change;

/// The sites where Ohm blocks nothing changed.
public sealed record SiteContentBlockingChanged(IReadOnlyList<SiteContentBlocking> Sites) : Change;

#endregion

#region Rejections

/// The core holds no content rule list of that identifier, such as one a
/// previous set named.
public sealed record ContentRuleListUnavailable(string Identifier) : Rejection;

/// A filter list's address is not an https address the core can download.
public sealed record FilterListAddressInvalid(string Url) : Rejection;

/// The person added as many filter lists as the core keeps.
public sealed record CustomFilterListLimitReached(int Limit) : Rejection;

/// The person's own filters are longer than the core keeps.
public sealed record CustomFiltersTooLarge(int LimitBytes) : Rejection;

/// A picked element's selector, or the page it was picked on, cannot make a
/// rule that hides it.
public sealed record ElementSelectorInvalid(string Selector) : Rejection;

#endregion

#region Validation

/// Whether an address can be added as a custom filter list now. Each platform
/// handles every case through its visitor.
[ContractUnion(HasVisitor = true)]
public abstract record CustomFilterListCheck;

/// The address is valid and the device has room for another custom filter list.
public sealed record CustomFilterListReady() : CustomFilterListCheck;

/// The address cannot be added now, with the message Settings shows under the field.
public sealed record CustomFilterListRejected(SettingsText Message) : CustomFilterListCheck;

#endregion
