namespace OhmKernel.Contracts;

/// A platform-owned action the core asks a host window or application to
/// perform, such as opening a native window, showing a picker, or driving a
/// host page surface. Each case is a concrete record with no kind parameters
/// or mode flags.
[ContractUnion(HasPerformer = true)]
public abstract record PlatformAction;

#region Windows and Chrome

/// Opens a normal browser window, optionally starting on `SpaceId` or loading
/// `InitialUrl`.
public sealed record OpenNormalWindow(Guid? SpaceId, string? InitialUrl) : PlatformAction;

/// Opens a temporary blank window, optionally seeded from `SpaceId`.
public sealed record OpenBlankWindow(Guid? SpaceId) : PlatformAction;

/// Opens a Quick Window, optionally associated with `SpaceId` or loading
/// `InitialUrl`.
public sealed record OpenQuickWindow(Guid? SpaceId, string? InitialUrl) : PlatformAction;

/// Opens a private browsing window, optionally loading `InitialUrl`.
public sealed record OpenPrivateWindow(string? InitialUrl) : PlatformAction;

/// Closes the host browser window.
public sealed record CloseHostWindow() : PlatformAction;

/// Opens the command palette ready to open a new tab.
public sealed record OpenNewTabPalette() : PlatformAction;

/// Opens the location palette, optionally prefilled with `InitialAddress`.
public sealed record OpenLocationPalette(string? InitialAddress) : PlatformAction;

/// Toggles visibility of the window's sidebar.
public sealed record ToggleSidebar() : PlatformAction;

/// Opens the `Surface` utility list, or closes it when it is already shown.
public sealed record ToggleUtility(UtilitySurface Surface) : PlatformAction;

/// Makes `Surface` the list the Common Lists button opens in the Space
/// `SpaceId`, as each Space keeps its own.
public sealed record ChooseUtilitySurface(Guid SpaceId, UtilitySurface Surface) : PlatformAction;

/// Applies `Filter` to the `Surface` utility list.
public sealed record ChooseUtilityFilter(UtilitySurface Surface, UtilityFilter Filter) : PlatformAction;

/// Opens the application's Settings surface.
public sealed record OpenSettings() : PlatformAction;

/// Opens Settings directly on the appearance page for `SpaceId`.
public sealed record OpenSpaceAppearance(Guid SpaceId) : PlatformAction;

/// Opens the platform's file picker to load a local file in a tab.
public sealed record OpenLocalFile() : PlatformAction;

/// Does what a row of the platform's own standard menus asks, which only the
/// platform can: editing text in what has the keyboard, full screen, or
/// arranging windows, on a platform without a menu bar whose application
/// menu the core lays out (`AppMenu`).
public sealed record PerformStandardMenuAction(StandardMenuAction Action) : PlatformAction;

#endregion

#region App and Space Services

/// Presents saved passwords for `SpaceId`.
public sealed record ShowPasswords(Guid SpaceId) : PlatformAction;

/// Closes private browsing for `WorkspaceId`.
public sealed record ClosePrivateBrowsing(Guid WorkspaceId) : PlatformAction;

/// Starts tab tidying for open tabs in `SpaceId`.
public sealed record TidyOpenTabs(Guid SpaceId) : PlatformAction;

/// Shows artwork credits for Space themes and backdrops.
public sealed record ShowArtworkCredits() : PlatformAction;

/// Shows the application's About panel.
public sealed record ShowAbout() : PlatformAction;

/// Checks for application updates.
public sealed record CheckForUpdates() : PlatformAction;

/// Opens the Getting Started flow.
public sealed record OpenGettingStarted() : PlatformAction;

/// Opens Ohm's Ask workbench tab in the shown Space.
public sealed record OpenAsk() : PlatformAction;

/// Shows Ohm's Ask panel beside the shown page, or hides it when it shows.
public sealed record ToggleAskPanel() : PlatformAction;

/// Shows Ohm's Ask panel with the shown page as its context.
public sealed record AskAboutPage() : PlatformAction;

#endregion

#region Clipboard and Notices

/// Copies each link's Super Copy address in `Links` to the system clipboard
/// and announces the copy.
public sealed record CopyLinkUrls(IReadOnlyList<CopiedLink> Links) : PlatformAction;

/// Copies `Link`'s core-escaped Markdown to the system clipboard and announces
/// the copy.
public sealed record CopyLinkMarkdown(CopiedLink Link) : PlatformAction;

/// Copies plain `Text` to the system clipboard and announces the copy.
public sealed record CopyPlainText(string Text) : PlatformAction;

/// Shows a non-modal notice describing `Rejection`.
public sealed record ShowRejectionNotice(Rejection Rejection) : PlatformAction;

/// Offers to take back the clear `ClearId` of `SpaceId`'s open tabs from the
/// window's notice, as the Mac's `BrowserRootModel+ClearUndo` does.
public sealed record OfferClearUndo(Guid SpaceId, Guid ClearId) : PlatformAction;

#endregion

#region Page and Engine

/// Reloads the host page identified by `PageId`.
public sealed record ReloadHostPage(Guid PageId) : PlatformAction;

/// Reloads the host page identified by `PageId`, bypassing cached resources.
public sealed record ReloadHostPageFromOrigin(Guid PageId) : PlatformAction;

/// Stops loading the host page identified by `PageId`.
public sealed record StopHostPage(Guid PageId) : PlatformAction;

/// Focuses utility search when available, or presents Find in Page for
/// `PageId`, matching `BrowserCommandActions.presentFind()` on macOS.
public sealed record PresentFindInPage(Guid? PageId) : PlatformAction;

/// Advances to the next Find match on `PageId`, matching
/// `BrowserMacCommand.findNext`.
public sealed record FindNextInPage(Guid? PageId) : PlatformAction;

/// Steps to the previous Find match on `PageId`, matching
/// `BrowserMacCommand.findPrevious`.
public sealed record FindPreviousInPage(Guid? PageId) : PlatformAction;

/// Applies zoom `Factor` to `PageId` and displays `Percent` in the zoom
/// indicator.
public sealed record ApplyPageZoom(Guid PageId, double Factor, int Percent) : PlatformAction;

/// Toggles Reader Mode on `PageId`.
public sealed record ToggleReaderMode(Guid PageId) : PlatformAction;

/// Starts interactive element blocking on `PageId`, on the element the person
/// last right-clicked there when `FromContextMenu`, as the Mac's page menu
/// starts it (`pickElementToBlock(fromContextMenu:)`).
public sealed record StartElementBlocking(Guid PageId, bool FromContextMenu) : PlatformAction;

/// Shows the web inspector for `PageId` on whichever panel was open last,
/// matching `BrowserMacCommand.showWebInspector` and `OpenInspector(pageId, null)`.
public sealed record ShowWebInspector(Guid PageId) : PlatformAction;

/// Shows the web inspector for `PageId` opened directly to `Panel`, matching
/// `OpenInspector(pageId, panel)`.
public sealed record ShowWebInspectorPanel(Guid PageId, InspectorPanel Panel) : PlatformAction;

/// Toggles visibility of the developer toolbar on the active page.
public sealed record ToggleDeveloperToolbar(Guid PageId) : PlatformAction;

/// Selects one of the page's viewport options in the window that presents it.
public sealed record SelectDeveloperViewport(Guid PageId, DeveloperViewportPreset Preset) : PlatformAction;

/// Copies the page as a full-page PNG to the system clipboard.
public sealed record CopyFullPageCapture(Guid PageId) : PlatformAction;

/// Frames a full-page PNG captured at Width points and offers to save it.
public sealed record SavePortraitCapture(Guid PageId, double Width) : PlatformAction;

/// Toggles visibility of the translation toolbar on the shown page.
public sealed record ToggleTranslationToolbar() : PlatformAction;

/// Translates `PageId`.
public sealed record TranslateHostPage(Guid PageId) : PlatformAction;

/// Presents the system share sheet for `PageId` using its Super Copy `Link`.
public sealed record ShareHostPage(Guid PageId, CopiedLink Link) : PlatformAction;

/// Exports `PageId` as a PDF document.
public sealed record ExportPageAsPdf(Guid PageId) : PlatformAction;

/// Saves `PageId` as a Web Archive.
public sealed record SavePageAsWebArchive(Guid PageId) : PlatformAction;

/// Opens the print sheet for `PageId`.
public sealed record PrintHostPage(Guid PageId) : PlatformAction;

/// Toggles region capture on `PageId`.
public sealed record TogglePageCapture(Guid PageId) : PlatformAction;

/// Shows the QR code for `PageId` encoding its Super Copy `Link`.
public sealed record ShowPageQrCode(Guid PageId, CopiedLink Link) : PlatformAction;

/// Presents Add to Home Screen for `PageId` on platforms that support it.
public sealed record AddPageToHomeScreen(Guid PageId) : PlatformAction;

/// Hides the compact mobile page toolbar.
public sealed record HideCompactToolbar() : PlatformAction;

/// Opens the next extension popup in the toolbar.
public sealed record OpenNextExtension() : PlatformAction;

/// Refreshes the favicon of `PageId`.
public sealed record RefreshHostPageIcon(Guid PageId) : PlatformAction;

/// Stops active tab sharing for `TabId`.
public sealed record StopHostTabSharing(Guid TabId) : PlatformAction;

/// Unloads the live host pages for `TabIds`.
public sealed record UnloadHostTabs(IReadOnlyList<Guid> TabIds) : PlatformAction;

#endregion

#region Inline Renaming

/// Shows the name of `TabId` in `SpaceId` for editing in place; `RenameTab`
/// commits what the person types.
public sealed record BeginTabRename(Guid SpaceId, Guid TabId) : PlatformAction;

/// Shows the name of `FolderId` in `SpaceId` for editing in place;
/// `RenameFolder` commits what the person types.
public sealed record BeginFolderRename(Guid SpaceId, Guid FolderId) : PlatformAction;

/// Shows the name of split `GroupId` in `SpaceId` for editing in place;
/// `NameSplit` commits what the person types.
public sealed record BeginSplitGroupRename(Guid SpaceId, Guid GroupId) : PlatformAction;

/// Shows the name of `SpaceId` for editing in place; `SetSpaceIdentity`
/// commits what the person types.
public sealed record BeginSpaceRename(Guid SpaceId) : PlatformAction;

#endregion

#region Pickers

/// Opens the icon picker for `TabId` in `SpaceId`.
public sealed record PickTabIcon(Guid SpaceId, Guid TabId) : PlatformAction;

/// Opens the icon picker for `FolderId` in `SpaceId`.
public sealed record PickFolderIcon(Guid SpaceId, Guid FolderId) : PlatformAction;

/// Opens the color picker for `FolderId` in `SpaceId`.
public sealed record PickFolderColor(Guid SpaceId, Guid FolderId) : PlatformAction;

/// Opens the icon picker for split `GroupId` in `SpaceId`.
public sealed record PickSplitGroupIcon(Guid SpaceId, Guid GroupId) : PlatformAction;

/// Opens the color picker for split `GroupId` in `SpaceId`.
public sealed record PickSplitGroupColor(Guid SpaceId, Guid GroupId) : PlatformAction;

/// Opens the ohm editor for `SpaceId`.
public sealed record EditSpaceOhm(Guid SpaceId) : PlatformAction;

#endregion

#region Confirmations

/// Prompts the person to confirm deleting `FolderId` in `SpaceId`.
public sealed record ConfirmDeleteFolder(Guid SpaceId, Guid FolderId) : PlatformAction;

/// Prompts the person to confirm clearing browsing history for `SpaceId`.
public sealed record ConfirmClearHistory(Guid SpaceId) : PlatformAction;

/// A Sub-Space that may take over a deleted primary's group, with the concrete
/// intent the platform sends unchanged when the person chooses it.
public sealed record SpaceDeletionSuccessor(Guid SpaceId, string Name, Intent Intent);

/// Prompts the person to confirm separating `SpaceId` from its Space group,
/// unlocking `UnlockingSpaceIds` first and then sending `Question`'s intent.
public sealed record ConfirmSeparateSpace(
    Guid SpaceId,
    IReadOnlyList<Guid> UnlockingSpaceIds,
    SettingsConfirmedCommit Question) : PlatformAction;

/// Prompts the person to confirm joining `SpaceId` into the Space group led by
/// `DestinationPrimaryId`, unlocking `UnlockingSpaceIds` first, sending
/// `Question`'s intent, and showing `UpdateNotice` on the device's first group.
public sealed record ConfirmJoinSpaceGroup(
    Guid SpaceId,
    Guid DestinationPrimaryId,
    IReadOnlyList<Guid> UnlockingSpaceIds,
    SettingsConfirmedCommit Question,
    SettingsText UpdateNotice) : PlatformAction;

/// Prompts the person to confirm deleting `SpaceId`, unlocking
/// `UnlockingSpaceIds` first when it hands a group over, and sending
/// `Question`'s intent — or the chosen successor's intent from `Successors`
/// when a primary with Sub-Spaces goes alone.
public sealed record ConfirmDeleteSpace(
    Guid SpaceId,
    IReadOnlyList<Guid> UnlockingSpaceIds,
    SettingsConfirmedCommit Question,
    IReadOnlyList<SpaceDeletionSuccessor> Successors) : PlatformAction;

/// Prompts the person to confirm deleting `SpaceId` along with its Sub-Spaces,
/// then sending `Question`'s intent.
public sealed record ConfirmDeleteSpaceWithSubSpaces(
    Guid SpaceId,
    SettingsConfirmedCommit Question) : PlatformAction;

/// Starts the platform's device-owner authentication exchange
/// (`BeginUnlockingSpace` / `FinishUnlockingSpace`) showing `Reason` to unlock
/// `SpaceId`, then sends `Intent`. Shows `RelockedMessage` when the Space
/// relocked during authentication, or `FailureMessage` when changing the lock
/// fails.
public sealed record BeginSpaceLockRemoval(
    Guid SpaceId,
    SettingsText Reason,
    SettingsText FailureMessage,
    SettingsText RelockedMessage,
    Intent Intent) : PlatformAction;

#endregion

#region Sidebar Selection

/// Selects every selectable sidebar item in `SpaceId`.
public sealed record SelectAllSidebarItems(Guid SpaceId) : PlatformAction;

/// Clears the sidebar selection in `SpaceId` when the selection revision
/// matches `ExpectedRevision`, or unconditionally when null.
public sealed record ClearSidebarSelection(Guid SpaceId, int? ExpectedRevision) : PlatformAction;

/// Adds `TabId` to the sidebar selection in `SpaceId`.
public sealed record AddTabToSidebarSelection(Guid SpaceId, Guid TabId) : PlatformAction;

/// Adds `FolderId` to the sidebar selection in `SpaceId`.
public sealed record AddFolderToSidebarSelection(Guid SpaceId, Guid FolderId) : PlatformAction;

/// Replaces the sidebar selection in `SpaceId` with `TabIds` and `FolderIds`
/// when the selection revision matches `ExpectedRevision`, or unconditionally
/// when null.
public sealed record ReselectSidebarItems(
    Guid SpaceId,
    IReadOnlyList<Guid> TabIds,
    IReadOnlyList<Guid> FolderIds,
    int? ExpectedRevision) : PlatformAction;

#endregion

#region Downloads, Peek and Extensions

/// Opens the downloaded file for `DownloadId`.
public sealed record OpenDownloadFile(Guid DownloadId) : PlatformAction;

/// Reveals the downloaded file for `DownloadId` in the platform file manager.
public sealed record RevealDownloadInFolder(Guid DownloadId) : PlatformAction;

/// Shows the downloaded file for `DownloadId` in Quick Look, as the Mac's
/// `BrowserFileDestinationOpener.previewFile` does.
public sealed record ShowDownloadPreview(Guid DownloadId) : PlatformAction;

/// Offers the downloaded file for `DownloadId` in the system share sheet, as
/// the Mac's `BrowserFileDestinationOpener.shareFile` does; the person
/// finishes the share there.
public sealed record BeginDownloadShare(Guid DownloadId) : PlatformAction;

/// Offers to save a copy of the downloaded file for `DownloadId` with the
/// Files picker, as the Mac's `BrowserFileDestinationOpener.saveFileToFiles`
/// does; the person picks where it goes.
public sealed record BeginDownloadSaveToFiles(Guid DownloadId) : PlatformAction;

/// Promotes the active Peek page into a tab in `SpaceId`.
public sealed record PromotePeekToSpace(Guid SpaceId) : PlatformAction;

/// Opens `Url`, a link on the page `PageId`, in a Peek over that page's tab,
/// as a page's context menu's Open Link in Peek does.
public sealed record OpenLinkInPeek(Guid PageId, string Url) : PlatformAction;

/// Prompts the person to confirm removing `ExtensionId` from `SpaceId`.
public sealed record ConfirmRemoveExtension(Guid SpaceId, string ExtensionId) : PlatformAction;

/// Refreshes toolbar extension actions after an extension change.
public sealed record RefreshExtensionActions() : PlatformAction;

/// Opens the side panel for `ExtensionId` in `SpaceId`.
public sealed record OpenExtensionSidePanel(Guid SpaceId, string ExtensionId) : PlatformAction;

#endregion

#region Settings

/// Floats a sample Peek over the Settings tab the window shows, so a person
/// can try the Peek they chose.
public sealed record PresentSamplePeek() : PlatformAction;

/// Opens `Url` in a new tab in the window's shown Space, as a community or
/// support link on About does.
public sealed record OpenWebLink(string Url) : PlatformAction;

/// Presents Ohm Setup starting on `Entry`, over the window or in its own
/// Setup window, as Advanced's Setup actions do.
public sealed record PresentSetup(SetupEntry Entry) : PlatformAction;

#endregion

/// Asks the platform to verify the device owner before sending the intent
/// that protects the Space with this profile, then locking it.
public sealed record VerifySpaceProtection(
    Guid SpaceId,
    Guid ProfileId,
    SettingsText Reason,
    SettingsText FailureMessage,
    Intent Intent) : PlatformAction;
