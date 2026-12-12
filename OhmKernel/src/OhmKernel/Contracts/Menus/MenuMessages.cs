using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// A menu built by the core: the ordered rows a platform presents.
public sealed record MenuAnswer(IReadOnlyList<MenuRow> Rows);

/// Ohm's rows in a page's context menu, which a platform places around its
/// engine's own rows: `Leading` ahead of them and `Trailing` after them, each
/// group set off by a separator. When `LeadsWithNewTab`, the engine's row that
/// opens the link in a new tab leads the menu, ahead of `Leading`.
public sealed record PageContentMenuAnswer(IReadOnlyList<MenuRow> Leading, IReadOnlyList<MenuRow> Trailing, bool LeadsWithNewTab);

#region Rows

/// One row of a `MenuAnswer`: an action, toggle, submenu, informational note,
/// section header, or separator.
[ContractUnion(HasVisitor = true)]
public abstract record MenuRow;

/// An actionable menu row that performs `Choice` when selected.
public sealed record MenuActionRow(
    MenuTitle Title,
    MenuIcon Icon,
    MenuChoice Choice,
    bool IsEnabled = true,
    bool IsDestructive = false,
    KeyCombination? Keys = null,
    bool IsOptionAlternate = false) : MenuRow;

/// A checkable menu row whose state is `IsChecked` and that performs `Choice`
/// when toggled.
public sealed record MenuToggleRow(
    MenuTitle Title,
    MenuIcon Icon,
    MenuChoice Choice,
    bool IsChecked,
    bool IsEnabled = true,
    KeyCombination? Keys = null,
    bool IsOptionAlternate = false) : MenuRow;

/// A submenu row opening nested `Items`.
public sealed record MenuSubmenuRow(
    MenuTitle Title,
    MenuIcon Icon,
    IReadOnlyList<MenuRow> Items,
    bool IsEnabled = true) : MenuRow;

/// A non-interactive informational row with a title and icon, such as a
/// selection count header.
public sealed record MenuNoteRow(MenuTitle Title, MenuIcon Icon) : MenuRow;

/// A section heading grouping the rows below it.
public sealed record MenuSectionHeaderRow(MenuTitle Title) : MenuRow;

/// A visual divider between groups of rows.
public sealed record MenuSeparatorRow() : MenuRow;

#endregion

#region Icons

/// The icon drawn beside a menu row.
[ContractUnion(HasVisitor = true)]
public abstract record MenuIcon;

/// A monochrome SF Symbol icon.
public sealed record SymbolMenuIcon(string Symbol) : MenuIcon;

/// An SF Symbol icon tinted with a brand color, such as a folder icon.
public sealed record TintedSymbolMenuIcon(string Symbol, BrandColor Tint) : MenuIcon;

/// A Space's ohm rendered with its symbol and branding.
public sealed record SpaceOhmMenuIcon(string Symbol, SpaceBranding Branding) : MenuIcon {
    #region Variables

    /// Everything a drawing of the ohm needs, worked out from `Branding` as a Space's own paint is.
    [Resolved]
    public SpacePaint Paint => Branding.Paint();

    #endregion
}

#endregion

#region Titles

/// A menu row's title, resolved directly into localized text in Swift and
/// English text in TypeScript when decoded from the wire.
[ContractUnion(ResolvesToText = true)]
public abstract record MenuTitle;

/// A plain title taken from a `MenuLabel`.
public sealed record MenuLabelTitle(MenuLabel Label) : MenuTitle;

/// A title taken from a `ShortcutCommand`, preferring its `MenuTitle` over its
/// `Title`.
[LocalizedSource(nameof(ShortcutCommand.MenuTitle), Fallback = nameof(ShortcutCommand.Title))]
public sealed record MenuCommandTitle(ShortcutCommand Command) : MenuTitle;

/// A counted title formatting a `MenuLabel` with `Count`.
public sealed record MenuCountTitle(MenuLabel Label, int Count) : MenuTitle;

/// A named title formatting a `MenuLabel` with `Argument`.
public sealed record MenuNamedTitle(MenuLabel Label, string Argument) : MenuTitle;

/// A title formatting a `MenuLabel` with another localized title, such as
/// "Open Page in %@" with an engine's name.
public sealed record MenuComposedTitle(MenuLabel Label, MenuTitle Argument) : MenuTitle;

/// A title formatting a two-part `MenuLabel` with a localized `First` and a
/// literal `Second`, such as a folder's section before its path.
public sealed record MenuPairTitle(MenuLabel Label, MenuTitle First, string Second) : MenuTitle;

/// A literal title supplied directly, such as a Space or folder name.
public sealed record MenuLiteralTitle(string Text) : MenuTitle;

/// A title naming a browsing engine.
[LocalizedSource(nameof(EngineKind.Title))]
public sealed record MenuEngineTitle(EngineKind Engine) : MenuTitle;

/// A title naming one of the menu bar's `ShortcutMenu`s.
public sealed record MenuShortcutMenuTitle(ShortcutMenu Menu) : MenuTitle;

/// A title naming who answers a command's keys while a page uses them too.
public sealed record MenuShortcutPreferenceTitle(ShortcutPreference Preference) : MenuTitle;

/// A title naming the choice that returns a site permission to Ask, such as
/// "Default (Block)" for automatic pop-ups.
[LocalizedSource(nameof(SitePermission.AskChoiceTitle))]
public sealed record MenuSitePermissionAskTitle(SitePermission Permission) : MenuTitle;

/// A title naming what a download's row does, `DownloadRowAction.Title`.
[LocalizedSource(nameof(DownloadRowAction.Title))]
public sealed record MenuDownloadActionTitle(DownloadRowAction Action) : MenuTitle;

/// A title naming where a finished download's file goes,
/// `DownloadDestination.Title`.
[LocalizedSource(nameof(DownloadDestination.Title))]
public sealed record MenuDownloadDestinationTitle(DownloadDestination Destination) : MenuTitle;

/// A title naming a utility list's filter, `UtilityFilter.Title`.
[LocalizedSource(nameof(UtilityFilter.Title))]
public sealed record MenuUtilityFilterTitle(UtilityFilter Filter) : MenuTitle;

/// A title naming a utility list, `UtilitySurface.Title`.
[LocalizedSource(nameof(UtilitySurface.Title))]
public sealed record MenuUtilitySurfaceTitle(UtilitySurface Surface) : MenuTitle;

/// A title naming the destructive row a utility list's filter menu appends,
/// `UtilitySurface.ClearActionTitle`, such as "Clear History".
[LocalizedSource(nameof(UtilitySurface.ClearActionTitle))]
public sealed record MenuUtilityClearTitle(UtilitySurface Surface) : MenuTitle;

#endregion

#region Choices

/// What choosing a menu row asks the core to do. Each case runs its own
/// behavior in the turn `ChooseMenuEntry` opens, after checking afresh that
/// the row it came from is still offered and enabled there.
[ContractUnion]
public abstract record MenuChoice {
    #region Abstract Methods

    /// Runs what choosing the row asks, in `turn`, or nothing when the row
    /// would no longer be offered or enabled.
    internal abstract void Perform(MenuTurn turn);

    #endregion
}

#endregion
