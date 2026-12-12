using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// An entry in the root of Site Controls that opens a page inside it.
public sealed record SiteControlPageLink(SiteControlLabel Title, string Symbol, string? Value = null, string? Host = null);

/// An offered action with the title, state and binding for the current document.
public sealed record SiteControlActionReading(SiteControlAction Action, string Title, string ShortTitle, string Symbol,
    bool IsAvailable, bool IsOn, KeyCombination? Keys);

/// The actions in one section of More Actions or its editor, in catalog order.
public sealed record SiteControlActionSection(SiteControlActionGroup Group, IReadOnlyList<SiteControlActionReading> Actions);

/// The editor and the action list share the catalog but present different subsets.
public sealed record SiteControlActionList(SiteControlPageLink Link, IReadOnlyList<SiteControlActionSection> More,
    IReadOnlyList<SiteControlActionSection> Editor, int MaximumSlots);

/// One of the profile's recent downloads as the compact list describes it.
public sealed record SiteControlDownloadReading(Guid Id, string Filename, DownloadPhase Phase, int? Percentage);

/// The recent downloads from this page's browser profile.
public sealed record SiteControlDownloads(SiteControlPageLink Link, string SpaceName, IReadOnlyList<SiteControlDownloadReading> Recent);

/// The Space chip identifies the page's Space, even if there is nowhere else to open it.
public sealed record SiteControlSpace(string Name, MenuIcon Icon, SiteControlSpaceMenu? Menu);

/// A badge in the ads and trackers card, with its display and activity state.
public sealed record SiteControlBlockingBadge(string Title, string Symbol, bool IsActive);

/// The settings and actions that describe what the page's Space blocks.
public sealed record SiteControlBlockingPage(SiteControlPageLink Link, string Detail, string Level,
    IReadOnlyList<SiteControlBlockingBadge> Badges, IReadOnlyList<SiteControlActionReading> Actions);

/// The page's zoom value and enabled stepper controls.
public sealed record SiteControlZoom(int Percentage, bool CanZoomOut, bool CanReset, bool CanZoomIn);

#endregion

/// The prepared navigation and secondary surfaces of a page's Site Controls.
public sealed record SiteControlNavigation(SiteControlSpace? Space, SiteControlPageLink? Connection,
    SiteControlPageLink? Extensions, SiteControlBlockingPage? Blocking, SiteControlZoom? Zoom,
    IReadOnlyList<SiteControlPageLink> RootPages, SiteControlDownloads Downloads, SiteControlActionList ActionList) {
    #region Actions - Reading

    internal static (IReadOnlyList<SiteControlActionReading> TopActions, SiteControlNavigation Navigation) Read(
        OhmApp app, Page page, SiteControlTarget target, CommandExecution run, bool showsExtensions, SiteBlockingReading? blocking, IReadOnlyList<PanelPermissionReading> permissions) {
        var platform = app.Device.Platform;
        var top = app.Device.SiteControlTopActions.Actions;
        var shortcuts = app.Device.Shortcuts(Engines.OfferedCommands(app.RegisteredEngines(), platform)).Bindings;
        var offered = SiteControlAction.All.Where(action => action.IsOffered(platform, page.Engine.Supports))
            .Select(action => ReadAction(action, run, shortcuts)).ToArray();
        var more = offered.Where(row => !top.Contains(row.Action)).ToArray();
        var editor = Sections(offered);
        var moreSections = Sections(more.Where(row => row.IsAvailable || !row.Action.ShowsOnlyWhenAvailable));
        var actions = new SiteControlActionList(new(SiteControlLabel.MoreActions, "ellipsis.circle", $"{more.Length}"),
            moreSections, editor, SiteControlTopActions.MaximumCount);
        var space = app.Pages.Shown(page);
        var destination = new SiteControlSpaceMenu(target);
        var chip = space is null ? null : new SiteControlSpace(space.Settings.Name, space.MenuIcon,
            destination.Destinations(app).Count == 0 ? null : destination);
        var site = target.Origin is not null;
        double defaultZoom = app.Device.Pages.DefaultZoom;
        var zoom = page.SiteControlShowsError ? null : new SiteControlZoom(
            PageZoomStep.Percent(run.CommandPage?.CurrentZoom(run, defaultZoom) ?? defaultZoom),
            run.Allows(ShortcutCommand.ZoomOut), run.Allows(ShortcutCommand.ActualSize), run.Allows(ShortcutCommand.ZoomIn));
        var downloads = DownloadsFor(app, page, space);
        var host = target.Origin is { } origin ? SiteControlDisplayText.FromHost(origin.Host) : null;
        IReadOnlyList<SiteControlPageLink> rootPages = site
            ? [new(SiteControlLabel.Permissions, "hand.raised", PermissionSummary(permissions), host),
                new(SiteControlLabel.SiteData, "externaldrive", Host: host), downloads.Link, actions.Link]
            : [downloads.Link, actions.Link];
        var navigation = new SiteControlNavigation(chip,
            site || page.SiteControlShowsError ? new(SiteControlLabel.Connection, "lock", Host: host) : null,
            showsExtensions ? new(SiteControlLabel.Extensions, "puzzlepiece.extension", Host: host) : null,
            BlockingFor(app, page, target, blocking, offered),
            zoom, rootPages, downloads, actions);
        SiteControlActionReading[] topActions = page.SiteControlShowsError ? [] : top
            .Select(action => ReadAction(action, run, shortcuts)).ToArray();
        return (topActions, navigation);
    }

    private static SiteControlActionReading ReadAction(SiteControlAction action, CommandExecution run,
        IReadOnlyList<ShortcutBinding> shortcuts) {
        bool on = action.OnWhileTabIs is { } placement && run.ShownTab?.Placement == placement;
        return new(action, (on ? action.OnTitle : null) ?? action.Title,
            (on ? action.OnShortTitle : null) ?? action.ShortTitle, (on ? action.OnSymbol : null) ?? action.Symbol,
            run.Allows(action), on, shortcuts.FirstOrDefault(binding => binding.Command == action.Command)?.Keys);
    }

    private static IReadOnlyList<SiteControlActionSection> Sections(IEnumerable<SiteControlActionReading> rows) =>
        [.. rows.GroupBy(row => row.Action.Group)
            .Select(group => new SiteControlActionSection(group.Key, group.ToArray()))];

    private static string PermissionSummary(IReadOnlyList<PanelPermissionReading> permissions) {
        var decided = permissions.Where(row => row.Selection is SiteControlDecisionTitle).ToArray();
        var allowed = decided.Where(row => row.Selection is SiteControlDecisionTitle { Decision.Grants: true }).ToArray();
        var counted = allowed.Length > 0 ? allowed : decided;
        if (counted.Length == 0) return SitePermissionDecision.Ask.Title;
        var label = allowed.Length > 0 ? SiteControlLabel.Allowed : SiteControlLabel.Blocked;
        return Format(label, counted.Length == 1 ? counted[0].Permission.Title : $"{counted.Length}");
    }

    private static SiteControlBlockingPage? BlockingFor(OhmApp app, Page page, SiteControlTarget target,
        SiteBlockingReading? blocking, IReadOnlyList<SiteControlActionReading> offered) {
        if (blocking is null || target.Origin is not { } origin) return null;
        var lists = app.Filters.States();
        var kinds = lists.Lists.Where(state => state.IsOn).SelectMany(state => state.List.Blocks).ToHashSet();
        var level = lists.IsCustomized ? SiteControlLabel.Custom.Text : lists.Level.Title;
        bool active = blocking.Switch.IsOn;
        var badges = new List<SiteControlBlockingBadge> { new(level, "shield.lefthalf.filled", false) };
        badges.AddRange(ContentBlockKind.All.Where(kinds.Contains).Select(kind => new SiteControlBlockingBadge(kind.Title, kind.Symbol, active)));
        bool hidesElements = page.SiteControlAddress is { } address && new PageBlocksElements(address).Answer(app);
        if (hidesElements) badges.Add(new(SiteControlLabel.HiddenByYou.Text, "rectangle.dashed", active));
        var rows = new[] { SiteControlAction.BlockElement, hidesElements ? SiteControlAction.ShowBlockedElements : null };
        return new(new(SiteControlLabel.Blocking, active ? "checkmark.shield" : "shield.slash", Host: SiteControlDisplayText.FromHost(origin.Host)),
            Format(active ? SiteControlLabel.BlockedOn : SiteControlLabel.AllowedOn, SiteControlDisplayText.FromHost(origin.Host)),
            level, badges, [.. rows.Select(action => offered.FirstOrDefault(reading => reading.Action == action)).OfType<SiteControlActionReading>()]);
    }

    private static string Format(SiteControlLabel label, string argument) =>
        label.Text.Replace("%@", argument, StringComparison.Ordinal);

    private static SiteControlDownloads DownloadsFor(OhmApp app, Page page, SpaceState? space) {
        const int limit = 6;
        var profile = app.Downloads.Ledger.Items.Where(download => download.ProfileId == page.ProfileId).ToArray();
        int transferring = profile.Count(download => download.Phase.IsTransferring);
        int unseen = DownloadBadgeState.Of(profile).NewCount;
        string? summary = transferring > 0 ? Format(SiteControlLabel.DownloadsInProgress, $"{transferring}")
            : unseen > 0 ? Format(SiteControlLabel.NewDownloads, $"{unseen}") : null;
        return new(new(SiteControlLabel.Downloads, "arrow.down.circle", summary), space?.Settings.Name ?? "",
            [.. profile.Take(limit).Select(download => new SiteControlDownloadReading(download.Id, download.Filename,
                download.Phase, download.Phase.IsTransferring ? (int)Math.Round(100 * download.Progress) : null))]);
    }

    #endregion
}
