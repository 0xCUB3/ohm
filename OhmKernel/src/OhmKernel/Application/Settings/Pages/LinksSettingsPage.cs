using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// Links settings, as the Mac's `BrowserLinkSettingsPane` shows them: where a
/// link from another app opens, how long a Quick Window lives, how Peek opens
/// and looks, and the routes that send links to a Space.
internal sealed class LinksSettingsPage() : SettingsPageDescription(Sections) {
    #region Static Variables

    /// The Space a link from another app opens in, as the Space row shows it:
    /// the one chosen while it is staying, else the current Space of the
    /// window that asked, or the launch Space when the shell names no window.
    private static readonly Func<SettingsPageContext, Guid?> ChosenSpaceId = context =>
        context.Spaces.FirstOrDefault(space => space.Id == context.Links.DestinationSpaceId)?.Id
            ?? context.Spaces.FirstOrDefault(space => space.Id == context.SelectedSpaceId)?.Id
            ?? context.LaunchSpaceId ?? context.Spaces.FirstOrDefault()?.Id;

    private static readonly IReadOnlyList<SettingsSectionDescription> Sections = [
        new(SettingsSection.ExternalLinks, [
            new MenuChoiceRowDescription<ExternalLinkDestination>(SettingsItem.ExternalLinkDestination,
                options: context => [.. ExternalLinkDestination.All.Where(destination => destination.OpeningOn(context.Platform) == destination)],
                isSelected: (context, destination) => context.Links.Destination.OpeningOn(context.Platform) == destination,
                title: destination => new SettingsExternalLinkDestinationText(destination),
                choosing: (_, destination) => new ChooseExternalLinkDestination(destination, SpaceId: null)),
            new MenuChoiceRowDescription<SpaceState>(SettingsItem.ExternalLinkSpace,
                options: context => context.Spaces,
                isSelected: (context, space) => space.Id == ChosenSpaceId(context),
                title: space => new SettingsLiteralText(space.Settings.Name),
                choosing: (context, space) => new ChooseExternalLinkDestination(context.Links.Destination, space.Id),
                icon: space => space.MenuIcon,
                offered: context => context.Links.Destination.OpeningOn(context.Platform).AsksForSpace)
        ]),
        new(SettingsSection.QuickWindow, [
            new MenuChoiceRowDescription<QuickWindowArchivePolicy>(SettingsItem.QuickWindowArchivePolicy,
                options: _ => QuickWindowArchivePolicy.All,
                isSelected: (context, policy) => context.Links.ArchivePolicy == policy,
                title: policy => new SettingsArchivePolicyText(policy),
                choosing: (_, policy) => new ChooseQuickWindowArchivePolicy(policy)),
            new SwitchRowDescription(SettingsItem.RemembersSpaceBySite, LinkBehavior.RemembersSpaceBySite)
        ], offered: context => context.Platform.SupportsQuickWindows),
        new(SettingsSection.Peek, [
            new SwitchRowDescription(SettingsItem.OpensPeekAutomatically, LinkBehavior.OpensPeekAutomatically),
            new MenuChoiceRowDescription<LinkPeekModifier>(SettingsItem.PeekModifier,
                options: _ => LinkPeekModifier.All,
                isSelected: (context, modifier) => context.Links.PeekModifier == modifier,
                title: (context, modifier) => context.Platform.HasCommandKey
                    ? new SettingsPeekModifierText(modifier)
                    : new SettingsPeekModifierKeyText(modifier),
                choosing: (_, modifier) => new ChoosePeekModifier(modifier)),
            new SwitchRowDescription(SettingsItem.DragsLinksToPeek, LinkBehavior.DragsLinksToPeek,
                offered: context => context.Platform.Peek.SupportsDraggingLinks),
            new SwitchRowDescription(SettingsItem.DimsPageBehindPeek, LinkBehavior.DimsPageBehindPeek,
                offered: context => context.Platform.Peek.SupportsBackgroundDimming),
            new NumberRowDescription(SettingsItem.PeekSize, AppearanceNumber.PeekSize, SettingsReadout.Percent,
                offered: context => context.Platform.Peek.SupportsSizing),
            new NumberRowDescription(SettingsItem.PeekOpenLength, AppearanceNumber.PeekOpenLength, SettingsReadout.Milliseconds),
            new ActionRowDescription(SettingsItem.TestPeek, _ => new SettingsImmediateCommit(new ShowSamplePeek()),
                symbol: "rectangle.on.rectangle", offered: context => context.Platform.Peek.SupportsSample)
        ], footnotes: [SettingsFootnote.PeekClicksAndDrags, SettingsFootnote.PeekClicks, SettingsFootnote.PeekClicksWithCtrl]),
        new(SettingsSection.Routing, [new SurfaceRowDescription(SettingsItem.LinkRoutes, SettingsSurface.LinkRoutes)],
            footnotes: [SettingsFootnote.LinkRoutes])
    ];

    #endregion
}
