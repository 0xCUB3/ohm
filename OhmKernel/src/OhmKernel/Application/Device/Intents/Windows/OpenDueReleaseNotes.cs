using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Opens the launch's release notes in the window's shown Space. A refused
/// open leaves the notes for another window to try.
public sealed record OpenDueReleaseNotes(Guid WindowId, string? Channel) : WindowIntent {
    #region Actions - Device

    internal override void Apply(Device device, DeviceTurn turn) {
        if (device.PendingReleaseNotes is not { } version) return;
        var window = device.Opened(WindowId);
        if (!window.Saved) return;
        var workspace = device.Workspace(window.WorkspaceId);
        var address = device.Platform.Updates.ReleaseNotesAddress(version, Channel);
        workspace.Handle(new OpenAddress(window.WorkspaceId, WindowId, window.ShownSpaceId, turn.Ids.Next(), address),
            turn.Now, turn.Ids, turn.Pages);
        _ = device.TakeReleaseNotes();
    }

    #endregion
}
