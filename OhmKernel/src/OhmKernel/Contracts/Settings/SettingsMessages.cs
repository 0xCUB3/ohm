namespace OhmKernel.Contracts;

/// The Settings destinations and per-Space tabs this device offers now, in
/// display order: the leading sidebar list, the trailing sidebar list after
/// Spaces, every offered destination (including Space-hosted and child
/// destinations), and the per-Space tabs.
public sealed record SettingsCatalogAnswer(
    IReadOnlyList<SettingsDestination> Leading,
    IReadOnlyList<SettingsDestination> Trailing,
    IReadOnlyList<SettingsDestination> Offered,
    IReadOnlyList<SettingsSpaceTab> SpaceTabs);

#region Pages

/// A Settings page as this device offers it now: its title and its groups of
/// rows, in order. A row or group whose feature this device or its engines do
/// not offer is absent rather than disabled.
public sealed record SettingsPageContentAnswer(SettingsText Title, IReadOnlyList<SettingsPageSection> Sections);

/// One group of rows on a page: its heading and the note under it, where it
/// has them, its rows in order, and what the group's one Reset commits:
/// present only on a group that puts its rows back together, as the Mac's
/// `OhmSettingsGroup` does, and only while at least one of them has moved
/// off its default.
public sealed record SettingsPageSection(SettingsSection Section, SettingsText? Title, SettingsText? Footer,
    IReadOnlyList<SettingsRow> Rows, SettingsCommit? Reset);

/// One row of a page: what it is, its title and the line under it, whether
/// the person can change it now, the control that shows and changes its
/// value, the quiet note beside that control while one applies, such as
/// "Customized", and what putting the row back as it ships commits, present
/// only while the row has moved off its default, as the Mac's
/// `OhmSettingRow` shows its reset.
public sealed record SettingsRow(SettingsItem Item, SettingsText Title, SettingsText? Subtitle, bool IsEnabled,
    SettingsControl Control, SettingsText? Note, SettingsCommit? Reset);

#endregion

#region Controls

/// How a row shows its value and lets the person change it. Each platform
/// draws every case through its visitor, so a case added here fails to
/// compile until each platform draws it.
[ContractUnion(HasVisitor = true)]
public abstract record SettingsControl;

/// A switch that is on or off, and what turning it the other way commits.
public sealed record SettingsSwitchControl(bool IsOn, SettingsCommit Toggle) : SettingsControl;

/// A choice from a menu of options, in order, one of which may be selected.
public sealed record SettingsMenuControl(IReadOnlyList<SettingsOption> Options) : SettingsControl;

/// A row the platform draws by hand.
public sealed record SettingsSurfaceControl(SettingsSurface Surface) : SettingsControl;

/// A number chosen with a slider: its value now, between `Minimum` and
/// `Maximum`, moving in `Step` from `Minimum` or freely where `Step` is null,
/// and the `Readout` for the value now; the row's reset puts its standard
/// back.
/// `Readouts` holds the readout of every value from `Minimum` to `Maximum` in
/// increments of `ReadoutInterval`, so a platform shows the readout of a value
/// the person is still dragging by the entry nearest it, half an interval
/// rounding up, without asking the core or writing text. Picking a value sends
/// `SetSettingsNumber` with `Target` as it came and the number picked, which
/// the core holds to the range and step.
public sealed record SettingsNumberControl(double Value, double Minimum, double Maximum, double? Step,
    SettingsText Readout, double ReadoutInterval, IReadOnlyList<SettingsText> Readouts, SettingsNumberTarget Target) : SettingsControl;

/// A button that does something: its `Title`, the SF Symbol drawn beside it
/// where it has one, whether it is drawn as destructive, what pressing it
/// commits, and whether it stands at the row's end, as Appearance's Reset
/// All does, rather than at its start.
public sealed record SettingsActionControl(SettingsText Title, string? Symbol, bool IsDestructive, SettingsCommit Action,
    bool StandsAtEnd) : SettingsControl;

/// A row that opens another Settings page, `Destination`, as Settings opens
/// any destination.
public sealed record SettingsDestinationControl(SettingsDestination Destination) : SettingsControl;

/// A row that leaves Settings for a page on the web: the whole row is pressed,
/// and an arrow at its end says it leaves, as About's community and support
/// rows are. `Open` is what pressing it commits.
public sealed record SettingsLinkControl(SettingsCommit Open) : SettingsControl;

/// One option of a menu: its title, the icon drawn beside it where it has
/// one, whether it is the one chosen now, and what choosing it commits.
public sealed record SettingsOption(SettingsText Title, MenuIcon? Icon, bool IsSelected, SettingsCommit Select);

/// A choice among a few options shown side by side, one of which may be
/// selected, as a segmented control shows them; choosing one commits what
/// it says.
public sealed record SettingsSegmentedControl(IReadOnlyList<SettingsOption> Options) : SettingsControl;

/// One row for each of the window's Spaces, in order, each of which opens
/// that Space's own tab in Settings, as the Mac's Privacy page leads to each
/// Space's Privacy. A page cannot list one row per Space, since a row is
/// known by its item alone, so the Spaces travel together.
public sealed record SettingsSpaceLinksControl(IReadOnlyList<SettingsSpaceLink> Links) : SettingsControl;

/// One Space a `SettingsSpaceLinksControl` lists: the Space, its name and
/// ohm, the tab of its page pressing it opens, and the accessibility
/// identifier the Mac's row for it ships with.
public sealed record SettingsSpaceLink(Guid SpaceId, SettingsText Name, MenuIcon Ohm, SettingsSpaceTab Tab,
    string AccessibilityIdentifier);

#endregion

#region Commits

/// What changing a row does: the core intent the platform sends back as it
/// is, at once or once the person confirms, or several such commits in
/// order, as a group's Reset makes them. The platform performs every case
/// through its performer, so a case added here fails to compile until each
/// platform performs it.
[ContractUnion(HasPerformer = true)]
public abstract record SettingsCommit;

/// Sends `Intent` at once.
public sealed record SettingsImmediateCommit(Intent Intent) : SettingsCommit;

/// Asks first, in a dialog with `Title`, `Message` and a confirm button
/// titled `ConfirmTitle`, drawn as destructive when `IsDestructive`, and sends
/// `Intent` once the person confirms.
public sealed record SettingsConfirmedCommit(SettingsText Title, SettingsText Message, SettingsText ConfirmTitle, bool IsDestructive,
    Intent Intent) : SettingsCommit;

/// Does each of `Commits` in order, as one press, as a group's Reset puts
/// back each of its rows that moved with that row's own reset.
public sealed record SettingsSequenceCommit(IReadOnlyList<SettingsCommit> Commits) : SettingsCommit;

#endregion
