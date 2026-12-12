using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// What activating a palette row does, which the platform performs: switch
/// to its tab, open its address, search with its provider, run its command,
/// open its settings page, show its Space, reopen its archived tab, copy its
/// answer, or narrow the palette to its scope.
internal sealed class PaletteActivation {
    #region Static Variables

    /// Shows a live tab.
    public static readonly PaletteActivation SwitchesToTab = new((projection, row, remember) =>
            PaletteProjection.Primary(new PaletteCommitMove(projection.Commit(new PaletteTabTarget(row.TabId!.Value), remember))));

    /// Opens an address.
    public static readonly PaletteActivation OpensAddress = new((projection, row, remember) =>
            projection.Open(row, remember));

    /// Opens the provider’s search address.
    public static readonly PaletteActivation Searches = new((projection, row, remember) =>
            projection.Open(row, remember));

    /// Runs a command in the host.
    public static readonly PaletteActivation RunsCommand = new((projection, row, remember) =>
            PaletteProjection.Primary(projection.Command(row, remember)));

    /// Opens the host’s Settings destination.
    public static readonly PaletteActivation OpensSettingsPage = new((projection, row, remember) =>
            PaletteProjection.Primary(projection.Settings(row, remember)));

    /// Shows a Space through the pager.
    public static readonly PaletteActivation ShowsSpace = new((projection, row, remember) =>
            PaletteProjection.Primary(projection.Space(row, remember)));

    /// Restores an archived tab.
    public static readonly PaletteActivation ReopensArchivedTab = new((projection, row, remember) =>
            PaletteProjection.Primary(new PaletteCommitMove(projection.Commit(new PaletteArchiveTarget(row.SubjectId!.Value), remember))));

    /// Copies a literal calculation result.
    public static readonly PaletteActivation CopiesAnswer = new((projection, row, remember) =>
            PaletteProjection.Primary(new PaletteCopyMove(row.Title)));

    /// Narrows to the row’s scope.
    public static readonly PaletteActivation EntersScope = new((projection, row, remember) =>
            PaletteProjection.Primary(PaletteProjection.Enter(row.Scope!, "")));

    #endregion

    #region Variables

    /// Builds the key choices for a row this activation runs.
    private readonly Func<PaletteProjection, PaletteRow, RememberPalettePick?,
        (PaletteKeyChoice Primary, IReadOnlyList<PaletteKeyChoice> Alternates)> project;

    #endregion

    #region Constructors

    /// Binds the row's typed move projection.
    private PaletteActivation(
        Func<PaletteProjection, PaletteRow, RememberPalettePick?,
            (PaletteKeyChoice Primary, IReadOnlyList<PaletteKeyChoice> Alternates)> project) {
        this.project = project;
    }

    #endregion

    #region Actions - Projection

    /// Binds this row's primary and alternate moves.
    internal (PaletteKeyChoice Primary, IReadOnlyList<PaletteKeyChoice> Alternates) Project(PaletteProjection projection,
        PaletteRow row, RememberPalettePick? remember) => project(projection, row, remember);

    #endregion
}
