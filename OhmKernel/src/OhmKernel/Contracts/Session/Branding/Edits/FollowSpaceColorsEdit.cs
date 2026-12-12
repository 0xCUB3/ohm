namespace OhmKernel.Contracts;

/// Makes the Space's ohm follow the Space's colors again, clearing any ohm-only palette.
public sealed record FollowSpaceColorsEdit : SpaceLookEdit {
    #region Actions - Applying

    internal override SpaceBranding Edited(SpaceBranding look) => look.FollowingSpaceColors();

    #endregion
}
