namespace OhmKernel.Contracts;

#region Models

/// A content rule list: the versioned identifier a rule-list store compiles it
/// under, and its WebKit content-rule JSON. That runs to many megabytes, so
/// `Path` names the file that holds it where there is one, which the platform
/// reads itself, away from its main thread; `Source` is the text otherwise.
public sealed record ContentRuleList(string Identifier, string? Path, string? Source);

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

/// How a filter list the device subscribes to stands.
///
/// It travels as its index in `All`, so `All` is append-only.
public sealed class FilterListHealth {
    #region Static Variables

    /// Not downloaded yet.
    public static readonly FilterListHealth Waiting = new(name: "waiting", note: "Not downloaded yet", isFailure: false);
    /// Downloaded, and in use.
    public static readonly FilterListHealth Current = new(name: "current", note: null, isFailure: false);
    /// The last update failed; the copy the device has, if any, stays in use.
    public static readonly FilterListHealth Failing = new(name: "failing", note: "Couldn’t update", isFailure: true);
    /// The last update brought more than Ohm takes; so too.
    public static readonly FilterListHealth TooLarge = new(name: "too-large", note: "Too large to use", isFailure: true);

    public static IReadOnlyList<FilterListHealth> All { get; } = [Waiting, Current, Failing, TooLarge];

    #endregion

    #region Variables

    public string Name { get; }

    /// What the settings say under the list, or null for nothing.
    [Localized]
    public string? Note { get; }

    public bool IsFailure { get; }

    #endregion

    #region Constructors

    private FilterListHealth(string name, string? note, bool isFailure) {
        Name = name;
        Note = note;
        IsFailure = isFailure;
    }

    #endregion
}

/// How often Ohm looks for new versions of the filter lists.
///
/// The device store spells it as its `Name`, so a name never changes. It
/// travels as its index in `All`, so `All` is append-only.
public sealed class FilterUpdateSchedule {
    #region Static Variables

    /// As often as each list asks, between twice a day and once a week.
    public static readonly FilterUpdateSchedule Automatic = new(name: "automatic", title: "Automatically", interval: null);
    public static readonly FilterUpdateSchedule Daily = new(name: "daily", title: "Every Day", TimeSpan.FromDays(1));
    public static readonly FilterUpdateSchedule Weekly = new(name: "weekly", title: "Every Week", TimeSpan.FromDays(7));
    /// Only when the person asks; a list the device lacks still arrives.
    public static readonly FilterUpdateSchedule Manual = new(name: "manual", title: "Manually", TimeSpan.MaxValue);

    public static IReadOnlyList<FilterUpdateSchedule> All { get; } = [Automatic, Daily, Weekly, Manual];

    #endregion

    #region Variables

    public string Name { get; }

    [Localized]
    public string Title { get; }

    /// How long a copy stays current, or null for as long as its list says.
    internal TimeSpan? Interval { get; }

    #endregion

    #region Constructors

    private FilterUpdateSchedule(string name, string title, TimeSpan? interval) {
        Name = name;
        Title = title;
        Interval = interval;
    }

    #endregion

    #region Actions - Lookup

    public static FilterUpdateSchedule? Named(string? name) => All.FirstOrDefault(schedule => schedule.Name == name);

    #endregion
}

/// What a switch for a kind shows: `IsOn` when any of its lists is on, and
/// `IsCustomized` when those are not the ones the switch itself turns on.
public sealed record FilterKindState(ContentBlockKind Kind, bool IsOn, bool IsCustomized);

/// A filter list as the settings show it: whether it is on, how it stands, when
/// its copy was last brought up to date, whether it updates by itself, and the
/// websites it applies on.
public sealed record FilterListState(FilterList List, Guid Id, bool IsOn, FilterListHealth Health, DateTimeOffset? UpdatedAt,
    bool UpdatesItself, FilterListScope Scope);

/// A download the platform makes for the core, named by `Id`: a filter list,
/// one the person added, or the resources the filter's scriptlets and
/// redirects use. `Url` is where it comes from, and the validators of the copy
/// the device holds make the download a conditional one.
public sealed record FilterDownload(Guid Id, string Url, string? EntityTag, string? LastModified);

/// A filter list the person added, by its address or, without one, as text
/// the device keeps, which applies while it is on. `Name` and `Summary` are
/// what the person calls it, or null for what it calls itself.
public sealed record CustomFilterList(Guid Id, string? Url, bool IsOn, string? Name, string? Summary, FilterListGroup Group);

/// A list the person added, as the settings show it: what they or the list
/// call it, or its address's host before a download names it, and the rest as
/// for a catalog list.
public sealed record CustomFilterListState(CustomFilterList List, string Title, FilterListHealth Health, DateTimeOffset? UpdatedAt,
    bool UpdatesItself, FilterListScope Scope);

/// Ad blocking as the settings show it: whether Ohm blocks at all, whether any
/// catalog list differs from what it starts as (`IsCustomized`), the switch
/// for each kind, in `ContentBlockKind.Switches` order, every catalog list, in
/// `FilterList.All` order, the lists the person added, in the order added,
/// their own filters, in the lists' syntax, and how often the lists update.
public sealed record FilterLists(bool IsOn, bool IsCustomized, IReadOnlyList<FilterKindState> Kinds,
    IReadOnlyList<FilterListState> Lists, IReadOnlyList<CustomFilterListState> CustomLists, string CustomFilters,
    FilterUpdateSchedule Schedule) {
    #region Variables

    public IReadOnlyList<FilterKindState> Kinds {
        get;
        init => field = [.. value];
    } = [.. Kinds];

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

    public bool Equals(FilterLists? other) => other is not null && IsOn == other.IsOn && IsCustomized == other.IsCustomized
        && Kinds.SequenceEqual(other.Kinds) && Lists.SequenceEqual(other.Lists) && CustomLists.SequenceEqual(other.CustomLists)
        && CustomFilters == other.CustomFilters && Schedule == other.Schedule;

    public override int GetHashCode() => HashCode.Combine(IsOn, IsCustomized, Lists.Count, CustomLists.Count, CustomFilters.Length);

    #endregion
}

/// What the settings tell of one filter list beyond its state: where its copy
/// comes from, what its header says of itself, how many rules it holds and how
/// large it is. Null for what the list or the device does not say.
public sealed record FilterListDetails(string? Address, string? Homepage, string? Version, string? License, int? Rules,
    int? Bytes);

/// A line of the person's filters Ohm can't use, counted from one, and why.
public sealed record FilterProblem(int Line, FilterProblemKind Kind);

/// Why a rule can't be used.
///
/// It travels as its index in `All`, so `All` is append-only.
public sealed class FilterProblemKind {
    #region Static Variables

    public static readonly FilterProblemKind Unreadable = new(name: "unreadable", text: "This isn’t a filter rule.");
    public static readonly FilterProblemKind Selector = new(name: "selector", text: "The selector isn’t valid.");
    public static readonly FilterProblemKind Option = new(name: "option", text: "Ohm doesn’t know this option.");
    public static readonly FilterProblemKind Scriptlet = new(name: "scriptlet", text: "The scriptlet isn’t valid.");
    public static readonly FilterProblemKind Unsupported = new(name: "unsupported", text: "Ohm can’t apply this kind of rule.");

    public static IReadOnlyList<FilterProblemKind> All { get; } = [Unreadable, Selector, Option, Scriptlet, Unsupported];

    #endregion

    #region Variables

    /// How the content filter spells it.
    public string Name { get; }

    [Localized]
    public string Text { get; }

    #endregion

    #region Constructors

    private FilterProblemKind(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    public static FilterProblemKind Named(string? name) => All.FirstOrDefault(kind => kind.Name == name) ?? Unreadable;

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
}

/// A website in the privacy report with the trackers blocked on it, or a
/// tracker with the websites it was blocked on (`Related`), each by its
/// registrable domain, and how many requests that was.
public sealed record PrivacyReportEntry(string Domain, IReadOnlyList<string> Related, int Requests);

/// What Ohm blocked in a Space's profile over the last 30 days: how many
/// requests, the share of the websites visited that contacted a tracker, in
/// percent, the websites by how many trackers were blocked on them and the
/// trackers by how many websites they were blocked on, the most first.
public sealed record PrivacyReport(int Requests, int ContactedPercent, IReadOnlyList<PrivacyReportEntry> Websites,
    IReadOnlyList<PrivacyReportEntry> Trackers);

/// Diagnostic explanation of how Ohm's content filter evaluates one network
/// request for a Space: whether blocking applies, whether the site is exempt,
/// the engine verdict, and the exact matching filter rule and source list.
public sealed record BlockedRequestExplanation(
    bool IsBlockingEnabled,
    bool IsSiteExempt,
    bool ShouldBlock,
    string Verdict,
    string? MatchedFilter,
    string? ExceptionFilter,
    string? MatchedListName,
    bool IsImportant,
    bool IsRedirect,
    bool FilterCompiling,
    IReadOnlyList<string> FailingLists) {
    #region Variables

    public IReadOnlyList<string> FailingLists {
        get;
        init => field = [.. value];
    } = [.. FailingLists];

    #endregion

    #region Actions - Equality

    public bool Equals(BlockedRequestExplanation? other) => other is not null
        && IsBlockingEnabled == other.IsBlockingEnabled
        && IsSiteExempt == other.IsSiteExempt
        && ShouldBlock == other.ShouldBlock
        && Verdict == other.Verdict
        && MatchedFilter == other.MatchedFilter
        && ExceptionFilter == other.ExceptionFilter
        && MatchedListName == other.MatchedListName
        && IsImportant == other.IsImportant
        && IsRedirect == other.IsRedirect
        && FilterCompiling == other.FilterCompiling
        && FailingLists.SequenceEqual(other.FailingLists);

    public override int GetHashCode() => HashCode.Combine(IsBlockingEnabled, IsSiteExempt, ShouldBlock, Verdict,
        MatchedFilter, ExceptionFilter, MatchedListName, FailingLists.Count);

    #endregion
}

#endregion

#region Changes

/// The content filter stopped more of the document a page shows, or the page
/// shows a new document.
public sealed record PageBlockingChanged(Guid PageId, PageBlocking Blocking) : Change;

/// Ad blocking changed: whether it is on, a list turned on or off, added, removed or
/// updated, or the person's own filters.
public sealed record FilterListsChanged(FilterLists Lists) : Change;

/// The content rule lists a page that blocks applies changed, after a list
/// was turned on or off or updated. Pages pick them up on their next
/// navigation.
public sealed record ContentRuleListsChanged(ContentRuleListSet Lists) : Change;

/// The filter that says what a document hides was replaced, as after a list
/// arrived or was turned on: every open document asks again.
public sealed record CosmeticFiltersChanged : Change;

/// The sites where Ohm blocks nothing changed.
public sealed record SiteContentBlockingChanged(IReadOnlyList<SiteContentBlocking> Sites) : Change;

#endregion

#region Rejections

/// The core holds no content rule list of that identifier, such as one a
/// previous set named.
public sealed record ContentRuleListUnavailable(string Identifier) : Rejection;

/// A filter list's address is not an https address the core can download.
public sealed record FilterListAddressInvalid(string Url) : Rejection;

/// Text added as a filter list holds no filter rule.
public sealed record FilterListTextInvalid : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "There are no filter rules in this.";

    #endregion
}

/// Text added as a filter list is larger, or holds more rules, than the core
/// takes.
public sealed record FilterListTextTooLarge : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This list is too large to use.";

    #endregion
}

/// A file the person opened as an ad blocker backup is none.
public sealed record FilterBackupInvalid : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This isn’t an Ad Blocker backup.";

    #endregion
}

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
