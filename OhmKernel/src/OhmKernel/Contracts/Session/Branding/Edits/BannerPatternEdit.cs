namespace OhmKernel.Contracts;

/// Draws `Pattern` on the Space's sidebar in the Space's wells.
public sealed record BannerPatternEdit(SpaceBannerPattern Pattern) : SpaceLookEdit {
    #region Actions - Applying

    internal override SpaceBranding Edited(SpaceBranding look) => look.WearingPattern(Pattern);

    #endregion
}
