namespace OhmKernel.Contracts;

/// Sets one of the Space's color wells (`Background`, `Accent`, or `Pattern`) to `Fill`.
public sealed record WellFillEdit(SpaceWell Well, ColorFill Fill) : SpaceLookEdit {
    #region Actions - Applying

    internal override SpaceBranding Edited(SpaceBranding look) => Well.Setting(look, Fill);

    #endregion
}
