namespace OhmKernel.Contracts;

/// A lesson of the Getting Started tabs chapter, as the Mac's
/// `BrowserGettingStartedLesson` teaches it with a pointer and the touch guide
/// teaches it with a finger: its number, titles, descriptions, action buttons,
/// pointer hint, navigation neighbours, and the rule that decides whether the
/// practice Space has completed it. A lesson travels as its index in `All`, so
/// `All` is append-only.
public sealed class GuideLesson {
    #region Static Variables

    /// Lesson 1: pinning an everyday app tab at the top of the sidebar.
    public static readonly GuideLesson Pin = new(
        name: "pin",
        number: 1,
        title: "Pin everyday apps",
        touchTitle: "Pin everyday apps",
        detail: "Pinned tabs live at the top and are for your everyday apps. Right-click Gmail and choose Pin Tab, or use the button below.",
        altKeyDetail: null,
        touchDetail: "Touch and hold Gmail, then choose Pin Tab. Pinned tabs stay at the top for your everyday apps.",
        actions: [PracticeAction.PinMail],
        touchActions: [PracticeAction.PinMail],
        pointerHint: null,
        nextName: "save",
        previousName: null,
        nextChapter: null,
        isDone: space => space.Tabs.Any(tab => tab.Url == PracticeTab.Mail.Url && tab.Placement == TabPlacement.Pinned));

    /// Lesson 2: saving a tab above the line so it stays until deleted.
    public static readonly GuideLesson Save = new(
        name: "save",
        number: 2,
        title: "Save a tab",
        touchTitle: "Save a tab",
        detail: "Saved tabs stay below your pins until you delete them. Save A weekend away and watch it move above the line.",
        altKeyDetail: null,
        touchDetail: "Saved tabs stay above the line until you delete them. The minus button unloads a saved tab while keeping it in your sidebar.",
        actions: [PracticeAction.SaveTrail],
        touchActions: [PracticeAction.SaveTrail],
        pointerHint: null,
        nextName: "folders",
        previousName: "pin",
        nextChapter: null,
        isDone: space => space.Tabs.Any(tab => tab.Url == PracticeTab.Trail.Url && tab.Placement == TabPlacement.Saved));

    /// Lesson 3: creating a folder and nesting another folder inside it.
    public static readonly GuideLesson Folders = new(
        name: "folders",
        number: 3,
        title: "Create folders and nested folders",
        touchTitle: "Organize with folders",
        detail: "Folders can hold tabs and other folders. Add Weekends, then put Ideas inside it. You can also use folders below the line for open tabs.",
        altKeyDetail: null,
        touchDetail: "Folders hold tabs and other folders. Add Weekends, then nest Ideas inside it. Folders also work below the line with open tabs.",
        actions: [PracticeAction.AddFolder, PracticeAction.NestFolder],
        touchActions: [PracticeAction.AddFolder, PracticeAction.NestFolder],
        pointerHint: null,
        nextName: "clear",
        previousName: "save",
        nextChapter: null,
        isDone: space => space.Folders.Any(folder => folder.ParentId is not null));

    /// Lesson 4: clearing open tabs below the line to Archive.
    public static readonly GuideLesson Clear = new(
        name: "clear",
        number: 4,
        title: "Clear open tabs",
        touchTitle: "Clear open tabs",
        detail: "Below the line are open tabs. They close automatically on your Space's cleanup schedule. Clear sends all but the tab you're on to Archive; hold Option to clear them all. Your pinned and saved tabs stay put.",
        altKeyDetail: "Below the line are open tabs. They close automatically on your Space's cleanup schedule. Clear sends all but the tab you're on to Archive; hold Alt to clear them all. Your pinned and saved tabs stay put.",
        touchDetail: "Tabs below the line close automatically on your Space’s cleanup schedule. Clear archives all but the tab you’re on, and Clear All Tabs in the Space’s ••• menu archives every one. Pinned and saved tabs stay.",
        actions: [],
        touchActions: [PracticeAction.ClearOtherTabs],
        pointerHint: "Use Clear on the line in the practice sidebar.",
        nextName: null,
        previousName: "folders",
        nextChapter: GuideChapter.SplitView,
        isDone: space => space.ArchivedTabs.Count > 0 && space.Tabs.Count(tab => !tab.Placement.IsDurable) <= 1);

    /// Every lesson, in the order the tabs chapter teaches them.
    public static IReadOnlyList<GuideLesson> All { get; } = [Pin, Save, Folders, Clear];

    #endregion

    #region Variables

    /// The lesson's stable spelling, used for lookup.
    public string Name { get; }

    /// The lesson's place in the chapter, counted from one.
    public int Number { get; }

    /// The lesson's title in the pointer guide.
    [Localized]
    public string Title { get; }

    /// The lesson's title in the touch guide.
    [Localized]
    public string TouchTitle { get; }

    /// The lesson's explanation in the pointer guide on platforms with Option.
    [Localized]
    public string Detail { get; }

    /// The lesson's explanation in the pointer guide on platforms with Alt instead
    /// of Option, or null when the wording does not name that modifier key.
    [Localized]
    public string? AltKeyDetail { get; }

    /// The lesson's explanation in the touch guide.
    [Localized]
    public string TouchDetail { get; }

    /// The practice action buttons shown for this lesson in the pointer guide.
    public IReadOnlyList<PracticeAction> Actions { get; }

    /// The practice action buttons shown for this lesson in the touch guide.
    public IReadOnlyList<PracticeAction> TouchActions { get; }

    /// The hint shown instead of action buttons in the pointer guide, or null.
    [Localized]
    public string? PointerHint { get; }

    /// The `Name` of the lesson after this one, or null on the last lesson.
    public string? NextName { get; }

    /// The `Name` of the lesson before this one, or null on the first lesson.
    public string? PreviousName { get; }

    /// The chapter that advancing past the last lesson opens, or null on earlier lessons.
    public GuideChapter? NextChapter { get; }

    /// Whether `space` is in a state that satisfies this lesson.
    private readonly Func<SpaceState, bool> isDone;

    #endregion

    #region Constructors

    private GuideLesson(string name, int number, string title, string touchTitle, string detail, string? altKeyDetail,
        string touchDetail, IReadOnlyList<PracticeAction> actions, IReadOnlyList<PracticeAction> touchActions,
        string? pointerHint, string? nextName, string? previousName, GuideChapter? nextChapter,
        Func<SpaceState, bool> isDone) {
        Name = name;
        Number = number;
        Title = title;
        TouchTitle = touchTitle;
        Detail = detail;
        AltKeyDetail = altKeyDetail;
        TouchDetail = touchDetail;
        Actions = actions;
        TouchActions = touchActions;
        PointerHint = pointerHint;
        NextName = nextName;
        PreviousName = previousName;
        NextChapter = nextChapter;
        this.isDone = isDone;
    }

    #endregion

    #region Actions - Lookup

    /// The lesson with spelling `name`, or null when none matches.
    public static GuideLesson? Named(string? name) => All.FirstOrDefault(lesson => lesson.Name == name);

    /// The lesson after this one, or null on the last lesson.
    public GuideLesson? Next() => Named(NextName);

    /// The lesson before this one, or null on the first lesson.
    public GuideLesson? Previous() => Named(PreviousName);

    /// The title this lesson shows on `platform`.
    public string TitleFor(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return platform.UsesTouchGuide ? TouchTitle : Title;
    }

    /// The description this lesson shows on `platform`.
    public string DetailFor(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return platform.UsesTouchGuide ? TouchDetail : platform.UsesOptionKey ? Detail : AltKeyDetail ?? Detail;
    }

    /// The action buttons this lesson offers on `platform`.
    public IReadOnlyList<PracticeAction> ActionsFor(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return platform.UsesTouchGuide ? TouchActions : Actions;
    }

    /// The hint shown beside this lesson on `platform`, or null when none applies.
    public string? HintFor(DevicePlatform platform) {
        ArgumentNullException.ThrowIfNull(platform);
        return platform.UsesTouchGuide ? null : PointerHint;
    }

    #endregion

    #region Actions - Progress

    /// Whether `space` satisfies this lesson's completion rule.
    internal bool IsDone(SpaceState space) {
        ArgumentNullException.ThrowIfNull(space);
        return isDone(space);
    }

    #endregion
}
