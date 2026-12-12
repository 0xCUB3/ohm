using System.Reflection;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Behavioral contracts for Getting Started practice actions, completion
/// tracking, refusals, and refresh declarations.
public sealed class GettingStartedPracticeTests {
    #region Actions - Practice Actions

    /// Each practice action leaves the exact workspace state the Mac's
    /// `BrowserGettingStartedLessonActions` and `BrowserGettingStartedPractice`
    /// leave, and re-running idempotent actions emits no further changes.
    [Fact]
    public void PracticeActionsLeaveMacStateAndAreIdempotent() {
        using var app = NewApp();
        var (workspaceId, windowId, spaceId) = OpenPractice(app);

        // Pin Gmail moves Mail to Pinned; re-pinning is a no-op as `BrowserStore.pinTab`.
        _ = app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.PinMail));
        var afterPin = PracticeSpace(app, workspaceId);
        Assert.Equal(TabPlacement.Pinned, TabByUrl(afterPin, PracticeTab.Mail).Placement);
        Assert.Contains(GuideLesson.Pin, app.Query(new PracticeLessons(workspaceId)).Completed);
        Assert.Empty(app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.PinMail)));

        // Save A weekend away moves Trail to Saved (top-level when no saved folder exists).
        _ = app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.SaveTrail));
        var afterSave = PracticeSpace(app, workspaceId);
        var savedTrail = TabByUrl(afterSave, PracticeTab.Trail);
        Assert.Equal(TabPlacement.Saved, savedTrail.Placement);
        Assert.Null(savedTrail.FolderId);
        Assert.Contains(GuideLesson.Save, app.Query(new PracticeLessons(workspaceId)).Completed);
        Assert.Empty(app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.SaveTrail)));

        // Add folder creates top-level saved "Weekends" with default color and symbol once.
        _ = app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.AddFolder));
        var afterAdd = PracticeSpace(app, workspaceId);
        var weekends = Assert.Single(afterAdd.Folders);
        Assert.Equal("Weekends", weekends.Title);
        Assert.Equal(TabPlacement.Saved, weekends.Location);
        Assert.Null(weekends.ParentId);
        Assert.Equal(FolderState.DefaultColor, weekends.Color);
        Assert.Equal(FolderState.DefaultSymbol, weekends.Symbol);
        Assert.DoesNotContain(GuideLesson.Folders, app.Query(new PracticeLessons(workspaceId)).Completed);
        Assert.Empty(app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.AddFolder)));

        // Nest folder creates saved "Ideas" inside "Weekends" with default color and symbol once.
        _ = app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.NestFolder));
        var afterNest = PracticeSpace(app, workspaceId);
        Assert.Equal(2, afterNest.Folders.Count);
        var ideas = Assert.Single(afterNest.Folders, folder => folder.ParentId == weekends.Id);
        Assert.Equal("Ideas", ideas.Title);
        Assert.Equal(TabPlacement.Saved, ideas.Location);
        Assert.Equal(FolderState.DefaultColor, ideas.Color);
        Assert.Equal(FolderState.DefaultSymbol, ideas.Symbol);
        Assert.Contains(GuideLesson.Folders, app.Query(new PracticeLessons(workspaceId)).Completed);
        Assert.Empty(app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.NestFolder)));

        // Fresh practice: NestFolder alone creates both Weekends and Ideas in one edit.
        var (nestWorkspace, nestWindow, _) = OpenPractice(app);
        _ = app.Send(new PerformPracticeAction(nestWorkspace, nestWindow, PracticeAction.NestFolder));
        var nestedSpace = PracticeSpace(app, nestWorkspace);
        var nestedParent = Assert.Single(nestedSpace.Folders, folder => folder.ParentId is null);
        var nestedChild = Assert.Single(nestedSpace.Folders, folder => folder.ParentId == nestedParent.Id);
        Assert.Equal("Weekends", nestedParent.Title);
        Assert.Equal("Ideas", nestedChild.Title);
        Assert.Contains(GuideLesson.Folders, app.Query(new PracticeLessons(nestWorkspace)).Completed);

        // SaveTrail when a saved folder already exists places Trail in the first saved folder, as Mac's `saveTab`.
        _ = app.Send(new PerformPracticeAction(nestWorkspace, nestWindow, PracticeAction.SaveTrail));
        var trailInFolder = TabByUrl(PracticeSpace(app, nestWorkspace), PracticeTab.Trail);
        Assert.Equal(TabPlacement.Saved, trailInFolder.Placement);
        Assert.Equal(nestedParent.Id, trailInFolder.FolderId);

        // ClearOtherTabs archives all open tabs except the shown one, leaving durable tabs intact.
        var (clearWorkspace, clearWindow, clearSpaceId) = OpenPractice(app);
        var mailId = TabByUrl(PracticeSpace(app, clearWorkspace), PracticeTab.Mail).Id;
        _ = app.Send(new ShowTab(clearWindow, clearSpaceId, mailId));
        _ = app.Send(new PerformPracticeAction(clearWorkspace, clearWindow, PracticeAction.ClearOtherTabs));
        var clearedSpace = PracticeSpace(app, clearWorkspace);
        var remainingOpen = Assert.Single(clearedSpace.Tabs, tab => !tab.Placement.IsDurable);
        Assert.Equal(mailId, remainingOpen.Id);
        Assert.Equal(2, clearedSpace.ArchivedTabs.Count);
        Assert.Contains(GuideLesson.Clear, app.Query(new PracticeLessons(clearWorkspace)).Completed);

        // SplitExampleTabs joins Packing list to A weekend away in a split and focuses Packing list.
        var (splitWorkspace, splitWindow, _) = OpenPractice(app);
        _ = app.Send(new PerformPracticeAction(splitWorkspace, splitWindow, PracticeAction.SplitExampleTabs));
        var splitSpace = PracticeSpace(app, splitWorkspace);
        var splitTrail = TabByUrl(splitSpace, PracticeTab.Trail);
        var splitPacking = TabByUrl(splitSpace, PracticeTab.Packing);
        Assert.NotNull(splitTrail.SplitGroupId);
        Assert.Equal(splitTrail.SplitGroupId, splitPacking.SplitGroupId);
        _ = spaceId;
    }

    #endregion

    #region Actions - Manual Completion

    /// Completing each lesson by hand through ordinary sidebar intents marks
    /// that lesson done in `PracticeLessons`.
    [Fact]
    public void LessonsReadAsDoneWhenCompletedByHand() {
        using var app = NewApp();
        var (workspaceId, windowId, spaceId) = OpenPractice(app);
        Assert.Empty(app.Query(new PracticeLessons(workspaceId)).Completed);

        var initial = PracticeSpace(app, workspaceId);
        var mail = TabByUrl(initial, PracticeTab.Mail);
        var trail = TabByUrl(initial, PracticeTab.Trail);

        // Pin Gmail by hand.
        _ = app.Send(new TogglePin(workspaceId, spaceId, mail.Id));
        Assert.Equal([GuideLesson.Pin], app.Query(new PracticeLessons(workspaceId)).Completed);

        // Save A weekend away by hand.
        _ = app.Send(new MoveTab(workspaceId, spaceId, trail.Id, TabPlacement.Saved, FolderId: null,
            BeforeTabId: null, LeavesSplit: false));
        Assert.Equal([GuideLesson.Pin, GuideLesson.Save], app.Query(new PracticeLessons(workspaceId)).Completed);

        // Create a folder and nest a folder inside it by hand with custom names.
        var parentId = Guid.NewGuid();
        var childId = Guid.NewGuid();
        _ = app.Send(new CreateFolder(workspaceId, spaceId, parentId, TabPlacement.Saved, ParentId: null,
            "My Folder", FolderState.DefaultColor, FolderState.DefaultSymbol, [], LeavesSplits: false));
        Assert.DoesNotContain(GuideLesson.Folders, app.Query(new PracticeLessons(workspaceId)).Completed);
        _ = app.Send(new CreateFolder(workspaceId, spaceId, childId, TabPlacement.Saved, ParentId: parentId,
            "Sub Folder", FolderState.DefaultColor, FolderState.DefaultSymbol, [], LeavesSplits: false));
        Assert.Equal([GuideLesson.Pin, GuideLesson.Save, GuideLesson.Folders],
            app.Query(new PracticeLessons(workspaceId)).Completed);

        // Clear all open tabs by hand.
        _ = app.Send(new ClearCurrentTabs(workspaceId, windowId, spaceId, Guid.NewGuid(), KeepsShownTab: false));
        Assert.Equal(GuideLesson.All, app.Query(new PracticeLessons(workspaceId)).Completed);
    }

    #endregion

    #region Actions - Refusals

    /// Practice actions and progress queries refuse with existing rejections
    /// when the workspace is not a practice workspace or required tabs are missing.
    [Fact]
    public void PracticeActionsRefuseWhenRequiredStateIsMissing() {
        using var app = NewApp();

        // Non-practice workspace is refused with UnknownWorkspace.
        var privateOpened = app.Send(new OpenWorkspace(WorkspaceKind.Private, Seed: null))
            .OfType<WorkspaceOpened>().Single();
        var privateWindow = Guid.NewGuid();
        _ = app.Send(new OpenWindow(privateWindow, privateOpened.WorkspaceId, Saved: false, CopyingWindowId: null,
            ShowingSpaceId: null, ShowingTabs: [], RestoresTabs: true));
        Assert.IsType<UnknownWorkspace>(Assert.Throws<Rejected>(() =>
            app.Send(new PerformPracticeAction(privateOpened.WorkspaceId, privateWindow, PracticeAction.PinMail))).Rejection);
        Assert.IsType<UnknownWorkspace>(Assert.Throws<Rejected>(() =>
            app.Query(new PracticeLessons(privateOpened.WorkspaceId))).Rejection);

        // Missing Gmail refuses PinMail with UnknownTab.
        var (workspaceId, windowId, spaceId) = OpenPractice(app);
        var mail = TabByUrl(PracticeSpace(app, workspaceId), PracticeTab.Mail);
        _ = app.Send(new DeleteTab(workspaceId, windowId, spaceId, mail.Id));
        Assert.IsType<UnknownTab>(Assert.Throws<Rejected>(() =>
            app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.PinMail))).Rejection);

        // Missing Trail refuses SaveTrail and SplitExampleTabs with UnknownTab.
        var trail = TabByUrl(PracticeSpace(app, workspaceId), PracticeTab.Trail);
        _ = app.Send(new DeleteTab(workspaceId, windowId, spaceId, trail.Id));
        Assert.IsType<UnknownTab>(Assert.Throws<Rejected>(() =>
            app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.SaveTrail))).Rejection);
        Assert.IsType<UnknownTab>(Assert.Throws<Rejected>(() =>
            app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.SplitExampleTabs))).Rejection);

        // With only one open tab left (Packing), ClearOtherTabs is refused with NoCurrentTabs.
        var packing = TabByUrl(PracticeSpace(app, workspaceId), PracticeTab.Packing);
        _ = app.Send(new ShowTab(windowId, spaceId, packing.Id));
        Assert.IsType<NoCurrentTabs>(Assert.Throws<Rejected>(() =>
            app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.ClearOtherTabs))).Rejection);

        // Running SplitExampleTabs twice is refused with AlreadyInSplit.
        var (splitWorkspace, splitWindow, _) = OpenPractice(app);
        _ = app.Send(new PerformPracticeAction(splitWorkspace, splitWindow, PracticeAction.SplitExampleTabs));
        Assert.IsType<AlreadyInSplit>(Assert.Throws<Rejected>(() =>
            app.Send(new PerformPracticeAction(splitWorkspace, splitWindow, PracticeAction.SplitExampleTabs))).Rejection);
    }

    #endregion

    #region Actions - Refresh Contract

    /// Every change declared in `[RefreshedBy]` on `PracticeLessons` is emitted
    /// by an operation that alters or invalidates the query's result.
    [Fact]
    public void PracticeLessonsRefreshContractCoversEveryMutatingChange() {
        var declared = typeof(PracticeLessons).GetCustomAttribute<RefreshedByAttribute>()!.Changes.ToHashSet();
        var observed = new HashSet<Type>();

        using var app = NewApp();
        var openedChanges = app.Send(new OpenWorkspace(WorkspaceKind.Practice, Seed: null));
        observed.UnionWith(openedChanges.Select(change => change.GetType()).Where(declared.Contains));
        var opened = openedChanges.OfType<WorkspaceOpened>().Single();
        var workspaceId = opened.WorkspaceId;
        var windowId = Guid.NewGuid();
        _ = app.Send(new OpenWindow(windowId, workspaceId, Saved: false, CopyingWindowId: null,
            ShowingSpaceId: null, ShowingTabs: [], RestoresTabs: true));

        // TabsChanged: pinning Gmail completes Pin.
        var pinChanges = app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.PinMail));
        Assert.Contains(pinChanges, change => change is TabsChanged);
        observed.UnionWith(pinChanges.Select(change => change.GetType()).Where(declared.Contains));

        // FoldersChanged: nesting folders completes Folders.
        var folderChanges = app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.NestFolder));
        Assert.Contains(folderChanges, change => change is FoldersChanged);
        observed.UnionWith(folderChanges.Select(change => change.GetType()).Where(declared.Contains));

        // ArchiveChanged: clearing open tabs completes Clear.
        var clearChanges = app.Send(new PerformPracticeAction(workspaceId, windowId, PracticeAction.ClearOtherTabs));
        Assert.Contains(clearChanges, change => change is ArchiveChanged);
        observed.UnionWith(clearChanges.Select(change => change.GetType()).Where(declared.Contains));

        // SpacesChanged: adding a Space emits SpacesChanged on the workspace.
        var spaceChanges = app.Send(new CreateSpace(workspaceId, windowId, Guid.NewGuid()));
        Assert.Contains(spaceChanges, change => change is SpacesChanged);
        observed.UnionWith(spaceChanges.Select(change => change.GetType()).Where(declared.Contains));

        // WorkspaceClosed: closing the practice workspace invalidates the query.
        _ = app.Send(new CloseWindow(windowId));
        var closeChanges = app.Send(new CloseWorkspace(workspaceId));
        Assert.Contains(closeChanges, change => change is WorkspaceClosed);
        observed.UnionWith(closeChanges.Select(change => change.GetType()).Where(declared.Contains));
        Assert.IsType<UnknownWorkspace>(Assert.Throws<Rejected>(() =>
            app.Query(new PracticeLessons(workspaceId))).Rejection);

        Assert.Equal(declared, observed);
    }

    #endregion

    #region Actions - Setup

    private static OhmApp NewApp() =>
        new(new AppConfiguration(StorageDirectory: null, DevicePlatform.Windows, ImportNames: null,
            Languages: ["en"], FilterResourcesUrl: null));

    private static (Guid WorkspaceId, Guid WindowId, Guid SpaceId) OpenPractice(OhmApp app) {
        var opened = app.Send(new OpenWorkspace(WorkspaceKind.Practice, Seed: null))
            .OfType<WorkspaceOpened>().Single();
        var windowId = Guid.NewGuid();
        _ = app.Send(new OpenWindow(windowId, opened.WorkspaceId, Saved: false, CopyingWindowId: null,
            ShowingSpaceId: null, ShowingTabs: [], RestoresTabs: true));
        return (opened.WorkspaceId, windowId, opened.Session.Spaces[0].Id);
    }

    private static SpaceState PracticeSpace(OhmApp app, Guid workspaceId) =>
        app.Device.Workspace(workspaceId).Current.Spaces[0];

    private static TabState TabByUrl(SpaceState space, PracticeTab target) =>
        space.Tabs.Single(tab => tab.Url == target.Url);

    #endregion
}
