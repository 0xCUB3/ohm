using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What a download's menus act on: a download of the profile of an unlocked
/// Space, which the Space's Downloads list shows.
internal sealed class DownloadMenuSubject {
    #region Variables

    /// The Space whose Downloads list shows the download.
    internal MenuSpace Scope { get; }

    /// The download as the ledger holds it now.
    internal DownloadState Download { get; }

    internal Guid WorkspaceId => Scope.WorkspaceId;

    internal Guid SpaceId => Scope.Space.Id;

    #endregion

    #region Constructors

    private DownloadMenuSubject(MenuSpace scope, DownloadState download) {
        Scope = scope;
        Download = download;
    }

    #endregion

    #region Actions - Reading

    /// The download `downloadId` of the profile of the unlocked Space
    /// `spaceId`, or null when the Space is gone or locked, or the download is
    /// gone or another profile's.
    internal static DownloadMenuSubject? Of(OhmApp app, Guid workspaceId, Guid? windowId, Guid spaceId, Guid downloadId) {
        if (MenuSpace.Unlocked(app, workspaceId, windowId, spaceId) is not { } scope) return null;
        var download = app.Downloads.Ledger.Items
            .FirstOrDefault(item => item.Id == downloadId && item.ProfileId == scope.Space.ProfileId);
        return download is null ? null : new(scope, download);
    }

    #endregion
}
