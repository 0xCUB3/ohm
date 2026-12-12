namespace OhmKernel.Contracts;

#region Changes

/// A close preparation ended: `Allowed` says every page it asked about may go
/// and still shows the document that agreed, and, for a quit, that the person
/// agreed to stop the downloads in progress.
public sealed record CloseReady(Guid RequestId, bool Allowed) : Change;

/// A close preparation is now waiting on a page with a pending question.
public sealed record ClosePageAsked(Guid PageId) : Change;

#endregion

#region Rejections

/// Another close preparation, `RequestId`, is still under way.
public sealed record ClosePreparationUnderway(Guid RequestId) : Rejection;

/// The app waits to quit while the engines erase the data of the Spaces
/// `SpaceIds` being deleted, which a quit would interrupt. The platform tells
/// the person and asks to quit again once a deletion attempt ends.
public sealed record SpaceDeletionUnderway(IReadOnlyList<Guid> SpaceIds) : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Ohm will quit once the Space is deleted.";

    #endregion
}

#endregion
