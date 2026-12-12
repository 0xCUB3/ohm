using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The opener offers a popup, then its own frame claims and moves the page.
/// A claim survives renderer reload and expires until the frame confirms the move.
internal sealed class OfferedWindowHandoff(OfferedWindowAdopted notice, DateTimeOffset expiresAt) {
    #region Variables

    internal OfferedWindowAdopted Notice { get; private set; } = notice;
    private bool completed;

    #endregion

    #region Actions - Presentation

    internal void Assign(Guid shellWindowId, ChangeFeed changes) {
        if (Notice.ShellWindowId is not null) return;
        Notice = Notice with { ShellWindowId = shellWindowId };
        changes.Publish(Notice);
    }

    internal bool Complete(Guid shellWindowId) {
        if (Notice.ShellWindowId != shellWindowId) return false;
        completed = true;
        return true;
    }

    /// Once claimed, a popup can finish even if its opener has closed.
    internal bool IsStranded(Pages pages) => !completed && (pages.Clock.Now >= expiresAt || Notice.ShellWindowId is null
        && (pages.Hosted(Notice.SourcePageId) is not { } source
            || !source.Phase.HoldsEnginePage
            || source.WindowId != Notice.WindowId
            || (source.TabId is not null && (Notice.SourceIsQuickWindow || pages.Tab(source) is null))
            || pages.Device.Snapshot(Notice.WorkspaceId, Notice.WindowId) is null));

    #endregion
}
