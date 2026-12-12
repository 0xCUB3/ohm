namespace OhmKernel.Contracts;

#region Models

/// The window, page, reading direction, and transient presentation facts a
/// platform passes when asking the core to perform a command, a Site Controls
/// action, or a menu choice.
public sealed record CommandContext(
    Guid? WindowId,
    Guid? PageId,
    InterfaceLayoutDirection LayoutDirection,
    CommandPageFacts? PageFacts = null,
    int? SelectionRevision = null);

/// Live page and chrome facts owned by the host window that the core does not
/// store itself, used to judge availability and step page zoom when a command
/// or Site Controls action runs.
public sealed record CommandPageFacts(
    bool HasDocument = false,
    double? CurrentZoom = null,
    bool CanToggleReaderMode = false,
    bool IsReaderModeActive = false,
    bool CanFindAgain = false,
    bool CanSearchUtility = false,
    bool HasDeveloperViewport = false,
    bool IsDeveloperModeEnabled = false,
    bool CanCapture = false,
    bool CanOpenNextExtension = false,
    bool CanAddToHomeScreen = false,
    bool CanHideToolbar = false);

#endregion

#region Changes

/// The core asks a host window (or the application when `WindowId` is null) to
/// perform `Action`.
public sealed record PlatformActionRequested(Guid? WindowId, PlatformAction Action) : Change;

#endregion
