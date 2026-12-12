namespace OhmKernel.Contracts;

/// An edit to how a Space looks, applied by <see cref="EditSpaceLook"/> and previewed by
/// <see cref="EditedLook"/>. Each case owns its rule and normalizes the look it makes.
[ContractUnion]
public abstract record SpaceLookEdit {
    #region Actions - Applying

    /// `look` with this edit applied and normalized.
    internal SpaceBranding Apply(SpaceBranding look) {
        ArgumentNullException.ThrowIfNull(look);
        return SpaceBranding.Normalized(Edited(look));
    }

    /// `look` with this edit's own rule applied, before normalization.
    internal abstract SpaceBranding Edited(SpaceBranding look);

    #endregion
}
