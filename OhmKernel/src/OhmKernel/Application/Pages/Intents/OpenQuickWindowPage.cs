using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens the page of a Quick Window created by the person. The browser window
/// supplies its workspace and Space when there is one. A standalone Quick
/// Window belongs to the persistent workspace. Its native frame owns its
/// engine page across interface reloads and also names the page.
public sealed record OpenQuickWindowPage(Guid ShellWindowId, Guid WorkspaceId, Guid SpaceId, Guid? WindowId) : PageIntent {
    #region Actions - Pages

    internal override void Apply(Pages pages, PageTurn turn) {
        if (pages.Hosted(ShellWindowId) is { QuickWindowFrameId: { } frame } && frame == ShellWindowId) return;
        new OpenPage(ShellWindowId, WorkspaceId, SpaceId, TabId: null,
            WindowId ?? ShellWindowId, TransientPresentation.QuickWindow)
            .Create(pages, turn, ShellWindowId, standalone: WindowId is null);
    }

    #endregion
}
