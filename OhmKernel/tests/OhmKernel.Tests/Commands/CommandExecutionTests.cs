using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

using Xunit;

namespace OhmKernel.Tests;

/// Behavioral contracts for core-executed commands (`PerformCommand`) and
/// Site Controls actions (`PerformSiteControlAction`): tab vs window closing,
/// saving/unsaving, RTL split moves, split focus wrapping, numbered
/// selections, Super Copy and Markdown escaping, zoom stepping, and platform
/// capability gating.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void DeveloperToolbarRespectsThePageOverrideBeforeAutomaticModeAndViewport() {
        var local = new DeveloperToolbarVisibility(AutomaticallyShows: true, Override: null, HasViewport: false,
            Scheme: "http", Host: "127.0.0.1");
        var shown = local.Read(DevicePlatform.Windows);
        Assert.True(shown.IsAutomatic);
        Assert.True(shown.IsVisible);
        Assert.False((local with { Override = false, HasViewport = true }).Read(DevicePlatform.Windows).IsVisible);
        Assert.False((local with { AutomaticallyShows = false }).Read(DevicePlatform.Windows).IsVisible);
        Assert.True((local with { AutomaticallyShows = false, HasViewport = true }).Read(DevicePlatform.Windows).IsVisible);
        Assert.False((local with { Host = "example.com" }).Read(DevicePlatform.Windows).IsVisible);
        Assert.True((local with { Override = true, Host = "example.com" }).Read(DevicePlatform.Windows).IsVisible);
    }

    [Theory]
    [InlineData("windows", true, false, true)]
    [InlineData("windows", false, false, false)]
    [InlineData("mobile", true, false, false)]
    [InlineData("windows", true, true, true)]
    [InlineData("windows", false, true, false)]
    [InlineData("mobile", true, true, false)]
    public void DeveloperCaptureRequiresPlatformAndEngineSupport(string platform, bool engineCaptures,
        bool showsFailure, bool canCapture) {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Named(platform));
        device.Register(EngineKind.Chromium, engineCaptures ? [EngineCapability.FullPageCapture] : []);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var tabId = TabId(session["spaces"]![0]!, 0);
        var window = device.Open(spaceId, (spaceId, tabId));
        const string address = "https://example.com/";
        var pageId = device.ShowPage(window, spaceId, tabId, new PageSnapshot(showsFailure ? null : address, null,
            "Example", false, PageSecurityFacts.Unknown, PageMediaActivity.None));
        if (showsFailure) {
            device.Report(new NavigationFailed(pageId,
                new PageFailure(NavigationError.CannotFindServer, address, ReplacedDocument: true, "net", -105)));
        }
        var context = ContextFor(window, pageId, pageFacts: new CommandPageFacts(HasDocument: !showsFailure));

        var rows = device.Query(new DeveloperCaptureMenu(context, OffersImageClipboard: true)).Rows.OfType<MenuActionRow>();
        Assert.Equal(canCapture, rows.Any(row => row.IsEnabled));
        var withoutClipboard = device.Query(new DeveloperCaptureMenu(context, OffersImageClipboard: false));
        Assert.DoesNotContain(withoutClipboard.Rows.OfType<MenuActionRow>(),
            row => row.Choice == new DeveloperCaptureChoice(DeveloperCaptureAction.Copy));

        var save = new DeveloperCaptureChoice(DeveloperCaptureAction.Portrait);
        var copy = new DeveloperCaptureChoice(DeveloperCaptureAction.Copy);
        var saveActions = PlatformActionsIn(device.Send(new ChooseMenuEntry(save, context)));
        var copyActions = PlatformActionsIn(device.Send(new ChooseMenuEntry(copy, context)));
        Assert.Equal(canCapture ? [new SavePortraitCapture(pageId, 720)] : [], saveActions);
        Assert.Equal(canCapture ? [new CopyFullPageCapture(pageId)] : [], copyActions);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void WindowsNetworkPanelRequiresAnInspectorForTheShownPage(bool canInspect) {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Windows);
        device.Register(EngineKind.Chromium, canInspect ? [EngineCapability.Inspector] : []);
        var space = session["spaces"]![0]!;
        var spaceId = SpaceId(space);
        var tabId = TabId(space, 0);
        var window = device.Open(spaceId, (spaceId, tabId));
        var pageId = device.ShowPage(window, spaceId, tabId,
            new PageSnapshot("https://example.com/", null, "Example", false, PageSecurityFacts.Unknown, PageMediaActivity.None));
        var context = ContextFor(window, pageId);
        var choice = new DeveloperInspectorChoice(SiteControlAction.ToggleNetworkPanel);

        var rows = device.Query(new DeveloperToolsMenu(context, OffersImageClipboard: false)).Rows;
        Assert.Equal(canInspect, rows.OfType<MenuActionRow>().Any(row => row.Choice == choice && row.IsEnabled));
        var actions = PlatformActionsIn(device.Send(new ChooseMenuEntry(choice, context)));
        Assert.Equal(canInspect ? [new ShowWebInspectorPanel(pageId, InspectorPanel.Network)] : [], actions);
    }

    [Fact]
    public void HostedPageZoomStepsFromTheLiveFactorAndStopsAtTheLimit() {
        var context = new StandaloneContext(DateTimeOffset.UnixEpoch);
        double? Target(PageZoomStep step, double current) =>
            new DescribePageZoomStep(step, current, DefaultZoom: 1.25).AnswerWithoutApp(context).Factor;

        Assert.Equal(1.25, Target(PageZoomStep.In, 1.1005));
        Assert.Equal(1.0, Target(PageZoomStep.Out, 1.1005));
        Assert.Null(Target(PageZoomStep.In, 3.0));
        Assert.Null(Target(PageZoomStep.Out, 0.5));
        Assert.Equal(1.25, Target(PageZoomStep.Reset, 1.25));
    }

    [Fact]
    public void ExtensionPopupCycleUsesLivePinStateAndClosesAfterTheLastPageAction() {
        var context = new StandaloneContext(DateTimeOffset.UnixEpoch);
        ExtensionAction Popup(string id, bool enabled = true) => new(id, id, "", null, false, enabled, true);
        ExtensionAction[] pinned = [Popup("second"), Popup("first"), Popup("disabled")];
        ExtensionAction[] page = [Popup("first"), Popup("other"), Popup("disabled", enabled: false), Popup("second")];

        ExtensionPopupStep Step(string? showing) => new NextExtensionPopup(pinned, page, showing).AnswerWithoutApp(context);

        Assert.Equal(new ExtensionPopupStep("second", false), Step(null));
        Assert.Equal(new ExtensionPopupStep("second", false), Step("outside-cycle"));
        Assert.Equal(new ExtensionPopupStep("first", false), Step("second"));
        Assert.Equal(new ExtensionPopupStep("other", false), Step("first"));
        Assert.Equal(new ExtensionPopupStep(null, true), Step("other"));
        Assert.Equal(new ExtensionPopupStep(null, false), new NextExtensionPopup([], [], null).AnswerWithoutApp(context));
    }

    private static IReadOnlyList<PlatformAction> PlatformActionsIn(IReadOnlyList<Change> changes) =>
        [.. changes.OfType<PlatformActionRequested>().Select(requested => requested.Action)];

    private static CommandContext ContextFor(Guid? windowId, Guid? pageId = null,
        InterfaceLayoutDirection? layout = null, CommandPageFacts? pageFacts = null) =>
        new(windowId, pageId, layout ?? InterfaceLayoutDirection.LeftToRight, pageFacts);

    /// Closing the shown tab archives an ordinary tab, puts a durable (pinned
    /// or saved) tab's page away while keeping the tab, closes a Start Page
    /// when another tab exists, and requests `CloseHostWindow` on the last
    /// Start Page (from `BrowserCommandActions.swift` `closeTabOrWindow()`).
    [Fact]
    public void CloseTabOrWindowClosesTabsBySectionAndRequestsCloseHostWindowOnTheLastStartPage() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var seedTabId = TabId(session["spaces"]![0]!, 0);
        var window = device.Open(spaceId, (spaceId, seedTabId));

        // Open one ordinary, one pinned, one saved, and one Start Page tab.
        var ordinaryId = Guid.NewGuid();
        var pinnedId = Guid.NewGuid();
        var savedId = Guid.NewGuid();
        var startPageId = Guid.NewGuid();
        device.Send(new OpenTab(device.Workspace, window, spaceId, ordinaryId,
            new TabContent("https://ordinary.example/", null, "Ordinary"), TabPlacement.Current,
            AfterTabId: null, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new OpenTab(device.Workspace, window, spaceId, pinnedId,
            new TabContent("https://pinned.example/", null, "Pinned"), TabPlacement.Pinned,
            AfterTabId: null, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new OpenTab(device.Workspace, window, spaceId, savedId,
            new TabContent("https://saved.example/", null, "Saved"), TabPlacement.Saved,
            AfterTabId: null, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new ShowStartPage(device.Workspace, window, spaceId, startPageId, OutsideSplits: true));

        // Start Page with other tabs present closes the Start Page rather than the window.
        Assert.Equal(startPageId, device.Tab(window, spaceId));
        var closedStart = device.Send(new PerformCommand(ShortcutCommand.CloseTabOrWindow, ContextFor(window)));
        Assert.Empty(PlatformActionsIn(closedStart));
        Assert.DoesNotContain(device.Authority.Current.Space(spaceId)!.Tabs, tab => tab.Id == startPageId);

        // Pinned tab keeps its record and puts its page away.
        device.Send(new ShowTab(window, spaceId, pinnedId));
        var closedPinned = device.Send(new PerformCommand(ShortcutCommand.CloseTabOrWindow, ContextFor(window)));
        Assert.Empty(PlatformActionsIn(closedPinned));
        Assert.Contains(device.Authority.Current.Space(spaceId)!.Tabs, tab => tab.Id == pinnedId);
        Assert.Contains(closedPinned.OfType<TabPagePutAway>(), putAway => putAway.TabId == pinnedId);

        // Saved tab keeps its record and puts its page away.
        device.Send(new ShowTab(window, spaceId, savedId));
        var closedSaved = device.Send(new PerformCommand(ShortcutCommand.CloseTabOrWindow, ContextFor(window)));
        Assert.Empty(PlatformActionsIn(closedSaved));
        Assert.Contains(device.Authority.Current.Space(spaceId)!.Tabs, tab => tab.Id == savedId);
        Assert.Contains(closedSaved.OfType<TabPagePutAway>(), putAway => putAway.TabId == savedId);

        // Ordinary tab is archived without closing the window.
        device.Send(new ShowTab(window, spaceId, ordinaryId));
        var closedOrdinary = device.Send(new PerformCommand(ShortcutCommand.CloseTabOrWindow, ContextFor(window)));
        Assert.Empty(PlatformActionsIn(closedOrdinary));
        Assert.DoesNotContain(device.Authority.Current.Space(spaceId)!.Tabs, tab => tab.Id == ordinaryId);
        Assert.Contains(device.Authority.Current.Space(spaceId)!.ArchivedTabs, archived => archived.Tab.Id == ordinaryId);

        // Leave only a single Start Page: CloseTabOrWindow asks to close the window.
        var loneStartId = Guid.NewGuid();
        device.Send(new ShowStartPage(device.Workspace, window, spaceId, loneStartId, OutsideSplits: true));
        foreach (var remaining in device.Authority.Current.Space(spaceId)!.Tabs
            .Where(tab => tab.Id != loneStartId)
            .Select(tab => tab.Id)
            .ToList()) {
            device.Send(new DeleteTab(device.Workspace, window, spaceId, remaining));
        }
        device.Send(new ShowTab(window, spaceId, loneStartId));
        Assert.Single(device.Authority.Current.Space(spaceId)!.Tabs);
        var closedWindow = device.Send(new PerformCommand(ShortcutCommand.CloseTabOrWindow, ContextFor(window)));
        Assert.Equal([new CloseHostWindow()], PlatformActionsIn(closedWindow));
        Assert.Single(device.Authority.Current.Space(spaceId)!.Tabs);
    }

    /// Closing the shown tab never loads another, so a window can show none
    /// while tabs stay open. Close Tab then takes those before the window, or
    /// they would be back once it reopens, but never one another window shows.
    [Fact]
    public void CloseTabOrWindowClosesUnloadedOpenTabsBeforeTheWindow() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var window = device.Open(spaceId, (spaceId, TabId(session["spaces"]![0]!, 0)));
        Guid[] opened = [Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid()];
        foreach (var id in opened)
            device.Send(new OpenTab(device.Workspace, window, spaceId, id,
                new TabContent("https://unloaded.example/", null, "Unloaded"), TabPlacement.Current,
                AfterTabId: null, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        var elsewhere = opened[1];
        device.Open(spaceId, (spaceId, elsewhere));
        Guid[] Open() => [.. device.Authority.Current.Space(spaceId)!.Tabs
            .Where(tab => tab.Placement == TabPlacement.Current && !tab.IsStartPage).Select(tab => tab.Id)];
        IReadOnlyList<PlatformAction> Close() =>
            PlatformActionsIn(device.Send(new PerformCommand(ShortcutCommand.CloseTabOrWindow, ContextFor(window))));
        device.Send(new ShowStartPage(device.Workspace, window, spaceId, Guid.NewGuid(), OutsideSplits: true));
        Assert.Empty(Close());
        Assert.Null(device.Tab(window, spaceId));

        foreach (var next in Open().Where(tab => tab != elsewhere).ToArray()) {
            Assert.Empty(Close());
            Assert.DoesNotContain(next, Open());
            Assert.Contains(device.Authority.Current.Space(spaceId)!.ArchivedTabs, archived => archived.Tab.Id == next);
        }

        Assert.Equal([elsewhere], Open());
        Assert.Equal([new CloseHostWindow()], Close());
        Assert.Equal([elsewhere], Open());
    }

    /// Saving moves an open tab into Saved Tabs, unsaving returns it to Current
    /// Tabs, and a Start Page is left untouched (from
    /// `BrowserCommandActions.toggleSelectedTabSaved`).
    [Fact]
    public void ToggleSelectedTabSavedTogglesBetweenCurrentAndSavedAndIgnoresTheStartPage() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var seedTabId = TabId(session["spaces"]![0]!, 0);
        var window = device.Open(spaceId, (spaceId, seedTabId));
        var tabId = Guid.NewGuid();
        device.Send(new OpenTab(device.Workspace, window, spaceId, tabId,
            new TabContent("https://current.example/", null, "Current"), TabPlacement.Current,
            AfterTabId: null, Shows: true, PlacesAsNewTab: false, SavesInSavedFolder: false));

        device.Send(new PerformCommand(ShortcutCommand.ToggleSelectedTabSaved, ContextFor(window)));
        Assert.Equal(TabPlacement.Saved, device.Authority.Current.Space(spaceId)!.Tabs.Single(tab => tab.Id == tabId).Placement);

        device.Send(new PerformCommand(ShortcutCommand.ToggleSelectedTabSaved, ContextFor(window)));
        Assert.Equal(TabPlacement.Current, device.Authority.Current.Space(spaceId)!.Tabs.Single(tab => tab.Id == tabId).Placement);

        var startPageId = Guid.NewGuid();
        device.Send(new ShowStartPage(device.Workspace, window, spaceId, startPageId, OutsideSplits: true));
        var startChanges = device.Send(new PerformCommand(ShortcutCommand.ToggleSelectedTabSaved, ContextFor(window)));
        Assert.Empty(startChanges);
        Assert.Equal(TabPlacement.Current, device.Authority.Current.Space(spaceId)!.Tabs.Single(tab => tab.Id == startPageId).Placement);
    }

    /// Moving a split card left/right honors reading direction: left steps
    /// toward the head in LTR and toward the tail in RTL (from
    /// `BrowserSplitCardMoveDirection.memberOffset(layoutDirection:)`).
    [Fact]
    public void MoveSplitCardLeftAndRightFollowReadingDirectionInLtrAndRtlLayouts() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var seedTabId = TabId(session["spaces"]![0]!, 0);
        var first = Guid.NewGuid();
        var second = Guid.NewGuid();
        var third = Guid.NewGuid();
        var window = device.Open(spaceId, (spaceId, seedTabId));
        device.Send(new OpenTab(device.Workspace, window, spaceId, first,
            new TabContent("https://one.example/", null, "One"), TabPlacement.Current,
            AfterTabId: null, Shows: true, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new OpenTab(device.Workspace, window, spaceId, second,
            new TabContent("https://two.example/", null, "Two"), TabPlacement.Current,
            AfterTabId: first, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new OpenTab(device.Workspace, window, spaceId, third,
            new TabContent("https://three.example/", null, "Three"), TabPlacement.Current,
            AfterTabId: second, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new JoinSplit(device.Workspace, window, spaceId, second, first, Index: null));
        device.Send(new JoinSplit(device.Workspace, window, spaceId, third, first, Index: null));
        device.Send(new ShowTab(window, spaceId, second));

        IReadOnlyList<Guid> Order() => device.Shown(window).Cards.Single(cards => cards.SpaceId == spaceId).TabIds;
        Assert.Equal([first, second, third], Order());

        // In LTR, moving left steps `second` toward the head (index 0).
        device.Send(new PerformCommand(ShortcutCommand.MoveSplitCardLeft, ContextFor(window, layout: InterfaceLayoutDirection.LeftToRight)));
        Assert.Equal([second, first, third], Order());

        // At the head in LTR, moving left again is a clean no-op (no exception).
        Assert.Empty(device.Send(new PerformCommand(ShortcutCommand.MoveSplitCardLeft, ContextFor(window, layout: InterfaceLayoutDirection.LeftToRight))));
        Assert.Equal([second, first, third], Order());

        // In RTL, the head sits on the right, so moving left steps `second` toward the tail (index 1).
        device.Send(new PerformCommand(ShortcutCommand.MoveSplitCardLeft, ContextFor(window, layout: InterfaceLayoutDirection.RightToLeft)));
        Assert.Equal([first, second, third], Order());

        // In RTL, moving right steps `second` back toward the head (index 0).
        device.Send(new PerformCommand(ShortcutCommand.MoveSplitCardRight, ContextFor(window, layout: InterfaceLayoutDirection.RightToLeft)));
        Assert.Equal([second, first, third], Order());
    }

    /// Focusing the next or previous split card wraps cleanly around both ends
    /// of the split (from `BrowserCommandActions.focusAdjacentSplitCard`).
    [Fact]
    public void SplitFocusWrapsAroundBothEndsOfASplit() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var seedTabId = TabId(session["spaces"]![0]!, 0);
        var first = Guid.NewGuid();
        var second = Guid.NewGuid();
        var third = Guid.NewGuid();
        var window = device.Open(spaceId, (spaceId, seedTabId));
        device.Send(new OpenTab(device.Workspace, window, spaceId, first,
            new TabContent("https://one.example/", null, "One"), TabPlacement.Current,
            AfterTabId: null, Shows: true, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new OpenTab(device.Workspace, window, spaceId, second,
            new TabContent("https://two.example/", null, "Two"), TabPlacement.Current,
            AfterTabId: first, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new OpenTab(device.Workspace, window, spaceId, third,
            new TabContent("https://three.example/", null, "Three"), TabPlacement.Current,
            AfterTabId: second, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new JoinSplit(device.Workspace, window, spaceId, second, first, Index: null));
        device.Send(new JoinSplit(device.Workspace, window, spaceId, third, first, Index: null));
        device.Send(new ShowTab(window, spaceId, first));

        // Previous from the first card wraps to the last card.
        device.Send(new PerformCommand(ShortcutCommand.FocusPreviousSplitCard, ContextFor(window)));
        Assert.Equal(third, device.Tab(window, spaceId));

        // Next from the last card wraps back to the first card.
        device.Send(new PerformCommand(ShortcutCommand.FocusNextSplitCard, ContextFor(window)));
        Assert.Equal(first, device.Tab(window, spaceId));

        // Next again advances to the middle card.
        device.Send(new PerformCommand(ShortcutCommand.FocusNextSplitCard, ContextFor(window)));
        Assert.Equal(second, device.Tab(window, spaceId));
    }

    /// Numbered tab and Space commands select the Nth sidebar stop or Space
    /// and do nothing past the end (from `NumberedSelection+Performer.swift`).
    [Fact]
    public void NumberedSelectionsSwitchToTheRequestedStopOrSpaceAndIgnoreOutOfRangeNumbers() {
        var session = TwoSpaceSession();
        using var device = new TestDevice(session);
        var firstSpace = SpaceId(session["spaces"]![0]!);
        var secondSpace = SpaceId(session["spaces"]![1]!);
        var seedTab = TabId(session["spaces"]![0]!, 0);
        var window = device.Open(firstSpace, (firstSpace, seedTab));
        var firstTab = Guid.NewGuid();
        var secondTab = Guid.NewGuid();
        device.Send(new OpenTab(device.Workspace, window, firstSpace, firstTab,
            new TabContent("https://one.example/", null, "One"), TabPlacement.Current,
            AfterTabId: null, Shows: true, PlacesAsNewTab: false, SavesInSavedFolder: false));
        foreach (var existing in device.Authority.Current.Space(firstSpace)!.Tabs
            .Where(tab => tab.Id != firstTab)
            .Select(tab => tab.Id)
            .ToList()) {
            device.Send(new DeleteTab(device.Workspace, window, firstSpace, existing));
        }
        device.Send(new OpenTab(device.Workspace, window, firstSpace, secondTab,
            new TabContent("https://two.example/", null, "Two"), TabPlacement.Current,
            AfterTabId: firstTab, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        device.Send(new ShowTab(window, firstSpace, firstTab));

        device.Send(new PerformCommand(ShortcutCommand.SelectTab2, ContextFor(window)));
        Assert.Equal(secondTab, device.Tab(window, firstSpace));

        device.Send(new PerformCommand(ShortcutCommand.SelectTab1, ContextFor(window)));
        Assert.Equal(firstTab, device.Tab(window, firstSpace));

        // Out-of-range tab number changes nothing.
        Assert.Empty(device.Send(new PerformCommand(ShortcutCommand.SelectTab9, ContextFor(window))));
        Assert.Equal(firstTab, device.Tab(window, firstSpace));

        device.Send(new PerformCommand(ShortcutCommand.SelectSpace2, ContextFor(window)));
        Assert.Equal(secondSpace, device.Space(window));

        // Out-of-range Space number changes nothing.
        Assert.Empty(device.Send(new PerformCommand(ShortcutCommand.SelectSpace9, ContextFor(window))));
        Assert.Equal(secondSpace, device.Space(window));
    }

    /// Copy commands run Super Copy (`LinkToCopy`) to strip tracking
    /// parameters and format Markdown in the core with bracket/backslash/paren
    /// escaping and host fallback (from `BrowserCopiedLink.markdown(title:)`
    /// and `LinkPreferenceTests`).
    [Fact]
    public void CopyCommandsStripTrackersAndEscapeMarkdownInCore() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var tabId = TabId(session["spaces"]![0]!, 0);
        var window = device.Open(spaceId, (spaceId, tabId));
        var trackedUrl = "https://example.com/wiki/Item_(v2)?id=7&utm_source=news&fbclid=IwAR0#top";
        var cleanedUrl = "https://example.com/wiki/Item_(v2)?id=7#top";
        var pageId = device.ShowPage(window, spaceId, tabId, new PageSnapshot(
            Url: trackedUrl,
            PendingUrl: null,
            Title: "  [Draft] A\\B  ",
            IsLoading: false,
            Security: PageSecurityFacts.Unknown,
            Media: PageMediaActivity.None));

        var copyUrl = Assert.IsType<CopyLinkUrls>(Assert.Single(PlatformActionsIn(
            device.Send(new PerformCommand(ShortcutCommand.CopyPageLink, ContextFor(window, pageId))))));
        var link = Assert.Single(copyUrl.Links);
        Assert.Equal(cleanedUrl, link.CleanedUrl);
        Assert.Equal(@"[\[Draft\] A\\B](https://example.com/wiki/Item_\(v2\)?id=7#top)", link.Markdown);

        var copyMd = Assert.IsType<CopyLinkMarkdown>(Assert.Single(PlatformActionsIn(
            device.Send(new PerformCommand(ShortcutCommand.CopyPageLinkAsMarkdown, ContextFor(window, pageId))))));
        Assert.Equal(link, copyMd.Link);

        // Blank title falls back to the cleaned URL's host.
        device.Report(new PageStateChanged(pageId, new PageSnapshot(
            Url: trackedUrl,
            PendingUrl: null,
            Title: "   ",
            IsLoading: false,
            Security: PageSecurityFacts.Unknown,
            Media: PageMediaActivity.None)));
        var fallbackMd = Assert.IsType<CopyLinkMarkdown>(Assert.Single(PlatformActionsIn(
            device.Send(new PerformCommand(ShortcutCommand.CopyPageLinkAsMarkdown, ContextFor(window, pageId))))));
        Assert.Equal(@"[example.com](https://example.com/wiki/Item_\(v2\)?id=7#top)", fallbackMd.Link.Markdown);
    }

    /// A command or Site Controls action whose platform capability is absent on
    /// the device does nothing when performed, while a platform with the
    /// capability performs it.
    [Fact]
    public void CommandsAndSiteActionsNotOfferedOnAPlatformDoNothing() {
        const string trackedAddress = "https://example.com/?utm_source=fixture";
        var session = SavedSession().Document["session"]!;
        (OhmApp App, Guid Window, Guid Page) OpenPageOn(DevicePlatform platform) {
            var app = new OhmApp(new AppConfiguration(null, platform));
            var binding = new RecordingEngine();
            var engine = app.RegisterEngine(
                new EngineRegistration(EngineKind.Chromium, EngineCapability.All, IsDefault: true),
                binding.Run);
            var workspace = TestWorkspaces.Open(app, session);
            var spaceId = SpaceId(session["spaces"]![0]!);
            var tabId = TabId(session["spaces"]![0]!, 0);
            var windowId = Guid.NewGuid();
            app.Send(new OpenWindow(windowId, workspace, Saved: false, null, spaceId, [new ShownTab(spaceId, tabId)],
                RestoresTabs: true));
            var pageId = Guid.NewGuid();
            app.Send(new OpenPage(pageId, workspace, spaceId, tabId, windowId));
            app.Report(engine, new PageCreated(pageId));
            app.Report(engine, new PageStateChanged(pageId, new PageSnapshot(
                trackedAddress, null, "Example", false, PageSecurityFacts.Unknown, PageMediaActivity.None)));
            app.Drain();
            return (app, windowId, pageId);
        }

        IReadOnlyList<SiteControlAction> windowsSiteActionsGated = [
            SiteControlAction.AddToHomeScreen, SiteControlAction.OpenInOtherEngine
        ];
        // The page and file commands the Windows window performs, as the Mac does.
        IReadOnlyList<ShortcutCommand> builtOnWindows = [
            ShortcutCommand.OpenFile, ShortcutCommand.BlockElement, ShortcutCommand.ExportPDF,
            ShortcutCommand.SaveWebArchive, ShortcutCommand.PrintPage, ShortcutCommand.ShowPageQRCode,
            ShortcutCommand.NewBlankWindow, ShortcutCommand.SharePage, ShortcutCommand.ToggleDeveloperToolbar,
            ShortcutCommand.CapturePage, ShortcutCommand.OpenNextExtension
        ];
        IReadOnlyList<SiteControlAction> siteActionsBuiltOnWindows = [
            SiteControlAction.BlockElement, SiteControlAction.ExportPDF, SiteControlAction.SaveWebArchive,
            SiteControlAction.Print, SiteControlAction.ShowQRCode, SiteControlAction.Share,
            SiteControlAction.ShowDeveloperToolbar, SiteControlAction.CapturePage
        ];

        var (windowsApp, window, pageId) = OpenPageOn(DevicePlatform.Windows);
        using (windowsApp) {
            foreach (var action in windowsSiteActionsGated) {
                Assert.False(action.IsOffered(DevicePlatform.Windows));
                Assert.Empty(windowsApp.Send(new PerformSiteControlAction(action, ContextFor(window, pageId))));
            }

            foreach (var command in builtOnWindows) {
                Assert.True(command.SupportsPlatform(DevicePlatform.Windows));
                Assert.NotEmpty(PlatformActionsIn(windowsApp.Send(new PerformCommand(command, ContextFor(window, pageId)))));
            }
            foreach (var action in siteActionsBuiltOnWindows) {
                Assert.True(action.IsOffered(DevicePlatform.Windows));
                Assert.NotEmpty(PlatformActionsIn(windowsApp.Send(new PerformSiteControlAction(action, ContextFor(window, pageId)))));
            }

            var share = Assert.IsType<ShareHostPage>(Assert.Single(PlatformActionsIn(
                windowsApp.Send(new PerformCommand(ShortcutCommand.SharePage, ContextFor(window, pageId))))));
            Assert.Equal("https://example.com/", share.Link.CleanedUrl);

            // Offered commands still run on Windows: ZoomIn steps from 1.0 to 1.1 and ShowWebInspector opens DevTools.
            var zoomChanges = windowsApp.Send(new PerformCommand(ShortcutCommand.ZoomIn, ContextFor(window, pageId)));
            var zoomAction = Assert.IsType<ApplyPageZoom>(Assert.Single(PlatformActionsIn(zoomChanges)));
            Assert.Equal(new ApplyPageZoom(pageId, 1.1, 110), zoomAction);
            Assert.Contains(zoomChanges.OfType<SiteZoomChanged>(), changed => changed.Host == "example.com" && changed.Factor == 1.1);
            var inspectChanges = windowsApp.Send(new PerformCommand(ShortcutCommand.ShowWebInspector, ContextFor(window, pageId)));
            Assert.Equal([new ShowWebInspector(pageId)], PlatformActionsIn(inspectChanges));

            var developerContext = ContextFor(window, pageId, pageFacts: new(HasDocument: true, CanCapture: true));
            Assert.Equal([new ToggleDeveloperToolbar(pageId)], PlatformActionsIn(
                windowsApp.Send(new PerformCommand(ShortcutCommand.ToggleDeveloperToolbar, developerContext))));
            Assert.Equal([new TogglePageCapture(pageId)], PlatformActionsIn(
                windowsApp.Send(new PerformCommand(ShortcutCommand.CapturePage, developerContext))));

            // Windows opens Quick and private windows as the Mac does: an empty Quick Window in the
            // shown Space, and the shown page's address in the private window.
            var quickChanges = windowsApp.Send(new PerformCommand(ShortcutCommand.NewQuickWindow, ContextFor(window, pageId)));
            Assert.IsType<OpenQuickWindow>(Assert.Single(PlatformActionsIn(quickChanges)));
            var privateChanges = windowsApp.Send(new PerformCommand(ShortcutCommand.OpenPageInPrivateWindow, ContextFor(window, pageId)));
            Assert.Equal([new OpenPrivateWindow(trackedAddress)], PlatformActionsIn(privateChanges));
        }

        // The Mac offers the remaining Site Controls actions gated off on Windows.
        var (macApp, macWindow, macPageId) = OpenPageOn(DevicePlatform.Desktop);
        using (macApp) {
            foreach (var action in windowsSiteActionsGated.Where(candidate => candidate != SiteControlAction.AddToHomeScreen
                && candidate != SiteControlAction.OpenInOtherEngine)) {
                Assert.True(action.IsOffered(DevicePlatform.Desktop));
                Assert.NotEmpty(PlatformActionsIn(macApp.Send(new PerformSiteControlAction(action, ContextFor(macWindow, macPageId)))));
            }
        }
    }

    /// Reader's menu and shortcut act on the live article the window reports.
    [Fact]
    public void WindowsReaderRequiresAnOfferFromTheLiveDocument() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session, platform: DevicePlatform.Windows);
        device.Register(EngineKind.Chromium, EngineCapability.Reader);
        var space = SpaceId(session["spaces"]![0]!);
        var tab = TabId(session["spaces"]![0]!, 0);
        var window = device.Open(space, (space, tab));
        var page = device.ShowPage(window, space, tab, PageSnapshot.Blank with { Url = "https://example.com/" });
        var command = ShortcutCommand.ToggleReaderMode;
        var choice = new MenuCommandChoice(command);
        var nonArticle = new CommandPageFacts(HasDocument: true);

        Assert.Empty(PlatformActionsIn(device.Send(new PerformCommand(command, ContextFor(window, page)))));
        Assert.Empty(PlatformActionsIn(device.Send(new ChooseMenuEntry(choice, ContextFor(window, page, pageFacts: nonArticle)))));

        var article = nonArticle with { CanToggleReaderMode = true };
        Assert.Equal([new ToggleReaderMode(page)], PlatformActionsIn(device.Send(
            new PerformCommand(command, ContextFor(window, page, pageFacts: article)))));

        var active = article with { IsReaderModeActive = true };
        var menus = device.Query(new AppMenu(window, page, active)).Rows.OfType<MenuSubmenuRow>();
        foreach (var menu in new[] { ShortcutMenu.View, ShortcutMenu.Page }) {
            var items = menus.Single(row => row.Title == new MenuShortcutMenuTitle(menu)).Items;
            var toggle = Assert.Single(items.OfType<MenuToggleRow>(), row => row.Choice == choice);
            Assert.True(toggle.IsEnabled);
            Assert.True(toggle.IsChecked);
        }
        Assert.Equal([new ToggleReaderMode(page)], PlatformActionsIn(device.Send(
            new ChooseMenuEntry(choice, ContextFor(window, page, pageFacts: active)))));
    }

    /// Published shortcut bindings include only commands the device's platform
    /// supports: Mobile keeps all seven Split View commands while dropping the
    /// four desktop-only commands, and Windows omits every unsupported command;
    /// Site Controls' Split With Next Tab stays Mac and Windows only.
    [Fact]
    public void PublishedShortcutBindingsFollowEachPlatformsCapabilities() {
        IReadOnlyList<ShortcutCommand> BindingsOn(DevicePlatform platform) {
            using var app = new OhmApp(new AppConfiguration(null, platform));
            var binding = new RecordingEngine();
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.All, IsDefault: true), binding.Run);
            var shortcuts = app.Query(new CatchUp()).Changes.OfType<ShortcutsChanged>().Single();
            return [.. shortcuts.Bindings.Select(entry => entry.Command)];
        }

        foreach (var platform in DevicePlatform.All) {
            var bound = BindingsOn(platform);
            Assert.Equal([.. ShortcutCommand.All.Where(command => command.SupportsPlatform(platform))], bound);
            Assert.All(bound, command => Assert.True(command.SupportsPlatform(platform)));
        }

        var mobile = BindingsOn(DevicePlatform.Mobile);
        IReadOnlyList<ShortcutCommand> splitCommands = [
            ShortcutCommand.SplitWithNextTab, ShortcutCommand.FocusNextSplitCard, ShortcutCommand.FocusPreviousSplitCard,
            ShortcutCommand.RemoveTabFromSplit, ShortcutCommand.SeparateSplitTabs, ShortcutCommand.MoveSplitCardLeft,
            ShortcutCommand.MoveSplitCardRight
        ];
        foreach (var split in splitCommands) Assert.Contains(split, mobile);
        Assert.DoesNotContain(ShortcutCommand.CapturePage, mobile);
        Assert.DoesNotContain(ShortcutCommand.NewBlankWindow, mobile);
        Assert.DoesNotContain(ShortcutCommand.ShowWebInspector, mobile);
        Assert.DoesNotContain(ShortcutCommand.ToggleDeveloperToolbar, mobile);

        // The Mac shows no developer toolbar, and opens Quick Windows as Windows does.
        var mac = BindingsOn(DevicePlatform.Desktop);
        Assert.DoesNotContain(ShortcutCommand.ToggleDeveloperToolbar, mac);
        Assert.Contains(ShortcutCommand.NewQuickWindow, mac);
        Assert.DoesNotContain(ShortcutCommand.NewQuickWindow, mobile);

        Assert.True(SiteControlAction.SplitWithNextTab.IsOffered(DevicePlatform.Desktop));
        Assert.True(SiteControlAction.SplitWithNextTab.IsOffered(DevicePlatform.Windows));
        Assert.False(SiteControlAction.SplitWithNextTab.IsOffered(DevicePlatform.Mobile));
    }

    /// Pinning past the pinned limit announces `ShowRejectionNotice` instead of
    /// throwing, and Site Controls actions without a command run their own
    /// behavior directly.
    [Fact]
    public void TogglePinAnnouncesRejectionAndSiteControlActionsRunTheirOwnBehavior() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        device.Register(EngineCapability.Inspector, EngineCapability.Zoom);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var tabId = TabId(session["spaces"]![0]!, 0);
        var window = device.Open(spaceId, (spaceId, tabId));
        var pageId = device.ShowPage(window, spaceId, tabId, new PageSnapshot(
            "https://example.com/", null, "Example", false, PageSecurityFacts.Unknown, PageMediaActivity.None));

        // Site Control action without a command opens its named inspector panel.
        var consoleChanges = device.Send(new PerformSiteControlAction(SiteControlAction.ToggleConsole, ContextFor(window, pageId)));
        Assert.Equal([new ShowWebInspectorPanel(pageId, InspectorPanel.Console)], PlatformActionsIn(consoleChanges));

        // Fill the pinned section to its limit, then ToggleSelectedTabPinned announces PinnedTabsFull.
        for (int index = 0; index < TabPlacement.Pinned.Capacity!.Value; index++) {
            device.Send(new OpenTab(device.Workspace, window, spaceId, Guid.NewGuid(),
                new TabContent($"https://pin{index}.example/", null, $"Pin {index}"), TabPlacement.Pinned,
                AfterTabId: null, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));
        }
        device.Send(new ShowTab(window, spaceId, tabId));
        var pinChanges = device.Send(new PerformCommand(ShortcutCommand.ToggleSelectedTabPinned, ContextFor(window)));
        var notice = Assert.IsType<ShowRejectionNotice>(Assert.Single(PlatformActionsIn(pinChanges)));
        Assert.IsType<PinnedTabsFull>(notice.Rejection);
    }

    /// A clear the commands make offers the window its Undo, carrying the
    /// clear the core remembers, and a clear that removes nothing offers none.
    [Fact]
    public void ClearCommandsOfferUndoOfTheClearTheyMade() {
        var session = SavedSession().Document["session"]!;
        using var device = new TestDevice(session);
        var spaceId = SpaceId(session["spaces"]![0]!);
        var window = device.Open(spaceId, (spaceId, TabId(session["spaces"]![0]!, 0)));
        var other = Guid.NewGuid();
        device.Send(new OpenTab(device.Workspace, window, spaceId, other,
            new TabContent("https://second.example/", null, "Second"), TabPlacement.Current,
            AfterTabId: null, Shows: false, PlacesAsNewTab: false, SavesInSavedFolder: false));

        var cleared = device.Send(new PerformCommand(ShortcutCommand.ClearOtherTabs, ContextFor(window)));
        var undo = Assert.IsType<OfferClearUndo>(Assert.Single(PlatformActionsIn(cleared)));
        Assert.Equal(spaceId, undo.SpaceId);
        Assert.Empty(PlatformActionsIn(device.Send(new PerformCommand(ShortcutCommand.ClearOtherTabs, ContextFor(window)))));

        device.Send(new RestoreClearedTabs(device.Workspace, window, spaceId, undo.ClearId));
        Assert.Contains(device.Authority.Current.KnownSpace(spaceId).Tabs, tab => tab.Id == other);
    }
}
