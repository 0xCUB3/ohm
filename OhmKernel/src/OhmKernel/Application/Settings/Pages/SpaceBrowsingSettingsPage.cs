using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// A Space's Browsing tab, as the Mac's `BrowserSettingsSpacePage` lays it
/// out: what the Space searches with and whether it suggests searches, each
/// following the device's default until the Space chooses its own, when it
/// archives tabs nobody uses and the way to archive them now
/// (`BrowserSpaceBrowsingSection`); the way into Autofill; whether its
/// group's Spaces show their own pinned tabs (`BrowserSpaceGroupPinnedTabsSection`);
/// and where its downloads go (`BrowserSpaceDownloadsSection`).
internal sealed class SpaceBrowsingSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.SpaceBrowsing, [
            new MenuChoiceRowDescription<SearchProvider?>(SettingsItem.SpaceSearch,
                options: SearchChoices,
                isSelected: (context, choice) => choice?.Name == ChosenSearch(context)?.Name,
                title: (context, choice) => choice is null
                    ? new SettingsLabelNamedText(SettingsLabel.DefaultNamed, new SettingsLiteralText(DefaultSearch(context).Title))
                    : new SettingsLiteralText(choice.Title),
                choosing: (context, choice) => new SetSpaceSearch(context.WorkspaceId, context.Space.Id, choice, ChosenSuggestions(context))),
            new MenuChoiceRowDescription<SpaceSuggestionChoice>(SettingsItem.SpaceSearchSuggestions,
                options: _ => SpaceSuggestionChoice.All,
                isSelected: (context, choice) => choice.Enabled == ChosenSuggestions(context),
                title: (context, choice) => choice.Title(context.Search),
                choosing: (context, choice) => new SetSpaceSearch(context.WorkspaceId, context.Space.Id, ChosenSearch(context),
                    choice.Enabled)),
            new MenuChoiceRowDescription<CurrentTabCleanup>(SettingsItem.CurrentTabCleanup,
                options: _ => CurrentTabCleanup.All,
                isSelected: (context, cleanup) => Browsing(context).CurrentTabCleanup == cleanup,
                title: cleanup => new SettingsCurrentTabCleanupText(cleanup),
                choosing: (context, cleanup) => new SetBrowsingPreferences(context.WorkspaceId, context.Space.Id, cleanup,
                    Browsing(context).ContentBlocking, Browsing(context).DataRetention)),
            new ActionRowDescription(SettingsItem.ArchiveCurrentTabsNow,
                context => new SettingsImmediateCommit(new CleanUpCurrentTabs(context.WorkspaceId, context.Space.Id)),
                enabled: context => Browsing(context).CurrentTabCleanup.Lifetime is not null)
        ], footnotes: [SettingsFootnote.SearchSuggestionsSendTyping]),
        new(SettingsSection.SpaceAutofill, [new DestinationRowDescription(SettingsItem.SpaceAutofill, () => SettingsDestination.Passwords)]),
        new(SettingsSection.SpacePinnedTabs, [
            new SwitchRowDescription(SettingsItem.SeparatePinnedTabs,
                isOn: context => context.Space.Settings.SeparatesPinnedTabs,
                setting: (context, on) => new SetSeparatePinnedTabs(context.WorkspaceId, context.Space.Id, on))
        ], offered: context => Group(context) is { Members.Count: > 1 }, footer: PinnedTabsNote),
        new(SettingsSection.SpaceDownloads, [
            new SwitchRowDescription(SettingsItem.AsksWhereToSaveDownloads,
                isOn: context => context.SpaceDownloads.AsksWhereToSave,
                setting: (context, on) => new SetSpaceDownloads(context.SpaceDownloads with { AsksWhereToSave = on }),
                offered: context => context.Platform.Downloads.AsksWhereToSave),
            new SurfaceRowDescription(SettingsItem.DownloadLocation, SettingsSurface.DownloadLocation,
                offered: context => context.Platform.Downloads.ChoosesSpaceFolder)
        ])
    ];

    #endregion

    #region Actions - Search

    /// The Space's browsing preferences.
    private static BrowsingPreferences Browsing(SettingsPageContext context) => context.Space.Settings.BrowsingPreferences;

    /// The default the Space follows: the private one in a private window.
    private static SearchProvider DefaultSearch(SettingsPageContext context) =>
        context.Search.DefaultFor(context.WorkspaceKind.IsPrivate);

    /// The provider the Space chose, as the core says it searches with, or
    /// null while it follows the default.
    private static SearchProvider? ChosenSearch(SettingsPageContext context) => Browsing(context).FollowsDefaultSearch
        ? null
        : context.Search.For(Browsing(context), context.WorkspaceKind.IsPrivate);

    /// Whether the Space suggests searches of its own choice, or null while
    /// it follows the default.
    private static bool? ChosenSuggestions(SettingsPageContext context) =>
        Browsing(context).FollowsDefaultSuggestions ? null : Browsing(context).SearchSuggestionsEnabled;

    /// The default, then every provider the device offers as one, then the
    /// Space's own where the device no longer offers it, as the Mac's picker
    /// lists them.
    private static IReadOnlyList<SearchProvider?> SearchChoices(SettingsPageContext context) {
        var offered = context.Search.DefaultChoices.ToList();
        IEnumerable<SearchProvider> own = ChosenSearch(context) is { } chosen && offered.All(provider => provider.Name != chosen.Name)
            ? [chosen]
            : [];
        return [null, .. offered, .. own];
    }

    #endregion

    #region Actions - Groups

    /// The group the Space belongs to.
    private static SpaceGroup? Group(SettingsPageContext context) => context.Session.GroupOf(context.Space.Id);

    /// What Separate Pinned Tabs does for the group now, naming its primary.
    private static SettingsText? PinnedTabsNote(SettingsPageContext context) {
        if (Group(context) is not { } group) return null;
        string primary = group.Primary.Settings.Name;
        return context.Space.Settings.SeparatesPinnedTabs
            ? new SettingsLabelNamedText(SettingsLabel.OwnPinnedTabs, new SettingsLiteralText(primary))
            : new SettingsLabelPairText(SettingsLabel.SharedPinnedTabs, primary, primary);
    }

    #endregion
}
