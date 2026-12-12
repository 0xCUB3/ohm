using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// One group of rows on a Settings page as the core describes it: its
/// section, its rows in order, the notes under it, of which a group reads the
/// first written for its platform, when this device offers the group, and
/// whether it puts its rows back together with one Reset, as the Mac's
/// `OhmSettingsGroup` does. A group none of whose rows is offered is
/// absent; one that declares no rows is only its note, present while it has
/// one, as the Mac's empty `Section` with a footer is.
internal sealed class SettingsSectionDescription {
    #region Variables

    private readonly SettingsSection section;
    private readonly IReadOnlyList<SettingsRowDescription> rows;
    private readonly IReadOnlyList<SettingsFootnote> footnotes;
    private readonly Func<SettingsPageContext, SettingsText?>? footer;
    private readonly Func<SettingsPageContext, bool> offered;
    private readonly bool offersReset;

    #endregion

    #region Constructors

    internal SettingsSectionDescription(SettingsSection section, IReadOnlyList<SettingsRowDescription> rows,
        IReadOnlyList<SettingsFootnote>? footnotes = null, Func<SettingsPageContext, bool>? offered = null,
        Func<SettingsPageContext, SettingsText?>? footer = null, bool offersReset = false) {
        this.section = section;
        this.rows = rows;
        this.footnotes = footnotes ?? [];
        this.footer = footer;
        this.offered = offered ?? (_ => true);
        this.offersReset = offersReset;
    }

    #endregion

    #region Actions - Answering

    /// The group as `context` shows it, or null where it is not offered or
    /// none of its rows is. A group that offers a Reset answers one while any
    /// row it shows has moved off its default: each such row's own reset, in
    /// the rows' order, done as one.
    internal SettingsPageSection? Section(SettingsPageContext context) {
        if (!offered(context)) return null;
        IReadOnlyList<SettingsRow> shown = [.. rows.Select(row => row.Row(context)).OfType<SettingsRow>()];
        var resolvedFooter = footer?.Invoke(context)
            ?? (footnotes.FirstOrDefault(note => note.ReadsOn(context.Platform)) is { } footnote
                ? new SettingsFootnoteText(footnote)
                : null);
        if (shown.Count == 0 && (rows.Count > 0 || resolvedFooter is null)) return null;
        IReadOnlyList<SettingsCommit> moved = offersReset ? [.. shown.Select(row => row.Reset).OfType<SettingsCommit>()] : [];
        var reset = moved.Count > 0 ? new SettingsSequenceCommit(moved) : null;
        return new SettingsPageSection(section, section.TitleText, resolvedFooter, shown, reset);
    }

    #endregion
}
