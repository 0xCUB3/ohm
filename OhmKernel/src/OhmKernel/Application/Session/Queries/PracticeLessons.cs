using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// Which lessons of the tabs chapter the practice workspace has completed.
public sealed record PracticeLessonProgress(IReadOnlyList<GuideLesson> Completed);

#endregion

/// Which lessons of the tabs chapter the practice workspace has completed,
/// derived from its practice Space's tabs, folders and archive. Refused with
/// `UnknownWorkspace` when the workspace is not open or is not a practice
/// workspace.
[RefreshedBy(
    typeof(ArchiveChanged),
    typeof(FoldersChanged),
    typeof(SpacesChanged),
    typeof(TabsChanged),
    typeof(WorkspaceClosed),
    typeof(WorkspaceOpened))]
public sealed record PracticeLessons(Guid WorkspaceId) : Query<PracticeLessonProgress> {
    #region Actions - Answering

    internal override PracticeLessonProgress Answer(OhmApp app) {
        var workspace = app.Device.Workspace(WorkspaceId);
        if (!workspace.Kind.IsPractice) throw new Rejected(new UnknownWorkspace(WorkspaceId));
        var space = workspace.Current.Spaces.FirstOrDefault() ?? throw new Rejected(new UnknownSpace(Guid.Empty));
        return new([.. GuideLesson.All.Where(lesson => lesson.IsDone(space))]);
    }

    #endregion
}
