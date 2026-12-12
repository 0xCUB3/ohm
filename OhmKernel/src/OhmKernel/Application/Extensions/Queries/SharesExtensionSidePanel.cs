using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Whether a window-scoped extension panel can follow focus to another page.
/// The two tabs must belong to the same profile and offer the global panel.
public sealed record SharesExtensionSidePanel(Guid? OpeningProfileId, Guid? FocusedProfileId,
    SidePanelScope OpeningScope, SidePanelScope FocusedScope) : StandaloneQuery<bool> {
    #region Actions - Answering

    internal override bool Answer(StandaloneContext context) =>
        OpeningProfileId is not null && OpeningProfileId == FocusedProfileId &&
        OpeningScope == SidePanelScope.Window && FocusedScope == SidePanelScope.Window;

    #endregion
}
