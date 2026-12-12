namespace OhmKernel.Contracts;

#region Queries

/// Where each password goes, in the order they were asked about.
public sealed record ImportPasswordRoutes(IReadOnlyList<ImportPasswordRoute> Routes);

/// The Spaces one password goes to, none when it goes nowhere.
public sealed record ImportPasswordRoute(IReadOnlyList<Guid> SpaceIds);

/// The setup a launch holds its windows back for until it finishes, or null
/// when it holds them back for none.
public sealed record LaunchSetupGate(SetupEntry? Setup);

#endregion

#region Changes

/// Whether this device has completed setup changed, or was read as the
/// device store adopted it.
public sealed record SetupCompletedChanged(bool Completed) : Change;

/// The manual setup this device holds changed, or ended when `Draft` is null.
public sealed record SetupDraftChanged(SetupDraft? Draft) : Change;

/// Setup over the workspace finished. The platform opens the Getting Started
/// guide in `GuideSpaceId`, the workspace's first Space, when it names one.
public sealed record SetupFinished(Guid WorkspaceId, Guid? GuideSpaceId) : Change;

/// Setup on this device changed, or ended when `Flow` is null.
public sealed record SetupFlowChanged(SetupFlowState? Flow) : Change;

/// Setup as it stands on this device, over the workspace `WorkspaceId`: how
/// the person arrived, what setup is doing, the browsers offered and chosen,
/// the import queue and the browser it is on, the review, why setup could not go
/// on, what it did last, and whether finishing opens the Getting Started
/// guide. `OpensOhmFromWelcome` is whether the welcome offers to open Ohm
/// rather than set it up, as it does once setup is done. `Look` is the look
/// the Spaces setup makes wear, which the stage and every preview follow.
/// `Place` is where the person stands in Setup's walk, `CameBack` is whether
/// the last move went back toward the welcome, and `Walk` holds the chips,
/// buttons and edited Space resolved for `Place`.
public sealed record SetupFlowState(Guid WorkspaceId, SetupEntry Entry, SetupPhase Phase,
    IReadOnlyList<ImportSource> Offered, IReadOnlyList<ImportSource> Selected, SetupImportQueue? Queue,
    ImportSource? Source, SetupImportReview? Review, SetupFailure? Failure, SetupSummary? Summary, bool OpensGuide,
    bool OpensOhmFromWelcome, SetupLook Look, SetupPlace Place, bool CameBack, SetupWalk Walk);

/// Setup's walk where the person stands: its steps as chips in order, each
/// open or not, reached or not, and what opening it sends; the step the walk
/// starts on, whose greeting the welcome says; the button on the leading side
/// where there is one, and the way on; and the Space the page edits, which the
/// preview shows, where it edits one.
public sealed record SetupWalk(IReadOnlyList<SetupWalkChip> Chips, SetupWalkStep Opening, SetupOfferedButton? Leading,
    SetupOfferedButton Forward, Guid? EditedSpaceId);

/// One step's chip: the step, whether its page or one under it is open,
/// whether the walk has reached it, and the `ShowSetupPlace` intent that opens it.
public sealed record SetupWalkChip(SetupWalkStep Step, bool IsOpen, bool IsReached, ShowSetupPlace Open);

/// A button the walk offers: which one, whether it can be pressed now, and
/// what pressing it does.
public sealed record SetupOfferedButton(SetupButton Button, bool IsEnabled, SetupMove Move);

/// Why setup could not go on, the browser it concerns, and the words of what
/// refused it, when something did.
public sealed record SetupFailure(SetupFailureReason Reason, ImportSource? Source, string? Detail);

/// What setup did last: the tabs, passwords and Spaces an import brought, or
/// the Spaces a manual setup created and the tabs it added; and the passwords
/// the setup's imports could not save.
public sealed record SetupSummary(bool IsImport, int TabCount, int PasswordCount, int SpaceCount, int UnsavedPasswordCount);

#endregion

#region Moves

/// What pressing a button of Setup's walk does. Each platform performs every
/// case through its performer, so a case added here fails to compile until
/// each platform performs it. A later walk move that sends a different intent
/// becomes a new `SetupMove` case with its own performer method rather than
/// widening `SetupGoMove`.
[ContractUnion(HasPerformer = true)]
public abstract record SetupMove;

/// Sends `Show` as it came.
public sealed record SetupGoMove(ShowSetupPlace Show) : SetupMove;

/// Finishes setup as the platform does: importing the Spaces the reviewed
/// browser brings first when `ImportsFirst`, unlocking the guide's Space when
/// the core asks, then sending `FinishSetup` and opening Ohm.
public sealed record SetupFinishMove(bool ImportsFirst) : SetupMove;

/// Leaves setup without finishing.
public sealed record SetupLeaveMove() : SetupMove;

#endregion

#region Rejections

/// The Space `SpaceId`, where the Getting Started guide opens, is locked.
public sealed record GuideSpaceLocked(Guid SpaceId) : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Unlock your first Space to open Getting Started.";

    #endregion
}

/// No manual setup is in progress on this device for the workspace.
public sealed record NoManualSetup : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Setup is no longer in progress. Start it again.";

    #endregion
}

/// Setup is not open on this device.
public sealed record NoSetup : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Setup is no longer open. Open it again.";

    #endregion
}

/// Setup is reading or importing a browser, so what it works on cannot change.
public sealed record SetupBusy : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Wait for setup to finish reading or importing.";

    #endregion
}

#endregion

#region Models

/// Where a password another browser keeps belongs: the profile it was saved
/// in and its site's host, and whether that site uses a secure scheme. The
/// password itself never crosses for routing.
public sealed record ImportPasswordSource(string ProfileName, string Host, bool IsSecure = true);

#endregion
