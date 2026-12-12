namespace OhmKernel.Contracts;

/// Finishes the Space's ohm with `Finish`, setting its surface and shadow together.
public sealed record OhmFinishEdit(OhmFinishChoice Finish) : SpaceLookEdit {
    #region Actions - Applying

    internal override SpaceBranding Edited(SpaceBranding look) =>
        look with { Ohm = Finish.Applying(look.Ohm), HasCustomAppearance = true };

    #endregion
}
