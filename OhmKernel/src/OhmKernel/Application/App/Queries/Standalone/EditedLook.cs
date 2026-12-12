using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// `Look` with `LookEdit` applied and normalized, for previewing an edit before
/// committing it to a Space. It reads no state, so a host may ask it without an
/// app.
public sealed record EditedLook(SpaceBranding Look, SpaceLookEdit LookEdit) : StandaloneQuery<SpaceBranding> {
    #region Actions - Answering

    internal override SpaceBranding Answer(StandaloneContext context) => LookEdit.Apply(Look);

    #endregion
}
