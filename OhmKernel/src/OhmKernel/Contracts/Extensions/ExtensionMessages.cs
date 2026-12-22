namespace OhmKernel.Contracts;

#region Models

/// What the person can change about an installed extension.
public enum ExtensionChange {
    Enable,
    Disable,
    Remove,
    Pin,
    Unpin
}

/// One extension of a profile: what it is, whether it is enabled, whether the
/// person may change it, which an extension a policy installed is not, the
/// permission warnings it carries as an engine words them, whether it came
/// from the Chrome Web Store, its options page, if it has one, whether the
/// toolbar shows it, and where it may use websites, which is null for one that
/// asks for none. An engine reports the extensions it keeps, the pinned ones
/// first in their order; the core publishes the one list the person has, and
/// says there which engines cannot run the extension, which an engine's own
/// report leaves empty. Its icon stays with the engine (`ExtensionIcons`).
public sealed record InstalledExtension(string Id, string Name, string Version, string Description, bool Enabled,
    bool Changeable, IReadOnlyList<string> Permissions, bool FromWebStore, string? OptionsUrl, bool Pinned,
    ExtensionSiteAccess? SiteAccess, IReadOnlyList<EngineKind> UnavailableEngines);

/// An extension install as the core runs it: the Space it installs in first,
/// the extension, where it stands, how many Spaces it installed in, and why it
/// failed, if it did.
public sealed record ExtensionInstallState(Guid InstallId, Guid SpaceId, string ExtensionId,
    ExtensionInstallStage Stage, int InstalledCount, ExtensionInstallFailure? Failure);

/// The Spaces a copy of an extension may go to, one for each profile, and
/// whether the core has heard what every profile a copy could go to holds, so
/// that none of those left out may still turn out to have the extension.
public sealed record ExtensionCopyDestinationList(IReadOnlyList<Guid> SpaceIds, bool Listed);

#endregion

#region Changes

/// The extensions of the profile `ProfileId` names, whichever engine shows its
/// pages, in the order the toolbar shows them. The core publishes them only
/// while no locked Space browses with the profile.
public sealed record InstalledExtensionsChanged(Guid ProfileId, IReadOnlyList<InstalledExtension> Extensions) : Change;

/// An extension install moved on.
public sealed record ExtensionInstallChanged(ExtensionInstallState Install) : Change;

/// Whether to install the extension install `InstallId` verified waits on the
/// person.
public sealed record ExtensionInstallAsked(Guid PromptId, Guid InstallId, ExtensionInstallQuestion Question) : Change;

#endregion

#region Rejections

/// The Space is a private window's, which runs no extension a person
/// installed, so its extensions cannot be listed, changed or installed.
public sealed record SpaceIsPrivate(Guid SpaceId) : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Extensions can’t be changed in a private window.";

    #endregion
}

/// No engine this app carries runs extensions.
public sealed record NoExtensionEngine : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "Extensions aren’t available on this device.";

    #endregion
}

/// The Space's profile has no such extension.
public sealed record UnknownExtension(string ExtensionId) : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "That extension is no longer installed.";

    #endregion
}

/// The store listing a review names is not on the page `PageId` in the
/// review's window and Space, or that page is gone.
public sealed record ExtensionReviewPageMismatch(Guid PageId) : Rejection;

/// The review of the extension install `InstallId` is not one the window
/// `WindowId` shows now, which may not cancel it.
public sealed record ExtensionReviewNotInWindow(Guid InstallId, Guid WindowId) : Rejection;

/// The install `InstallId` was started or canceled bare, where the platform
/// installs only through a review a window shows: `BeginExtensionReview`
/// starts one and `CancelExtensionReview` cancels it.
public sealed record ExtensionInstallNeedsReview(Guid InstallId) : Rejection;

/// The person may not change the extension, as one a policy installed.
public sealed record ExtensionNotChangeable(string ExtensionId) : Rejection {
    #region Variables

    /// What the person is told.
    [Localized]
    public string Message => "This extension is managed for you and can’t be changed.";

    #endregion
}

#endregion
