namespace OhmKernel.Contracts;

/// Paints one ohm layer (`Field`, `SecondField`, `Band`, `Emblem`, `Border`, or `Edge`) with `Fill`.
public sealed record OhmLayerFillEdit(OhmLayer Layer, ColorFill Fill) : SpaceLookEdit {
    #region Actions - Applying

    internal override SpaceBranding Edited(SpaceBranding look) => Layer.Setting(look, Fill);

    #endregion
}
