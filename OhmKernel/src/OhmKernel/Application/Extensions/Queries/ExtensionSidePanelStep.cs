using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// The operation a window should take for an extension's request.
public sealed record ExtensionSidePanelOperation(bool Opens, bool Closes);

#endregion

/// Resolves an engine or menu request against the panel the tab currently shows.
public sealed record ExtensionSidePanelStep(SidePanelRequest Request, bool IsShowing)
    : StandaloneQuery<ExtensionSidePanelOperation> {
    #region Actions - Answering

    internal override ExtensionSidePanelOperation Answer(StandaloneContext context) =>
        new(Opens: !IsShowing && Request is SidePanelRequest.Open or SidePanelRequest.Toggle,
            Closes: IsShowing && Request is SidePanelRequest.Close or SidePanelRequest.Toggle);

    #endregion
}
