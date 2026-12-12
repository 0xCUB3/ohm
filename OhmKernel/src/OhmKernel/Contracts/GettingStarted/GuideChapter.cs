namespace OhmKernel.Contracts;

/// A chapter of the Getting Started guide, as the Mac's
/// `BrowserGettingStartedChapter` orders them: its number, picker title,
/// heading, introduction, whether it teaches lessons beside the practice
/// window, whether its practice shows a Split View, and which chapter follows.
/// A chapter travels as its index in `All`, so `All` is append-only.
public sealed class GuideChapter {
    #region Static Variables

    /// Chapter 1: pinning, saving, nesting folders and clearing open tabs.
    public static readonly GuideChapter Tabs = new(
        name: "tabs",
        number: 1,
        pickerTitle: "Tabs & folders",
        title: "Tabs and folders",
        introduction: "Pinned apps stay at the top, saved tabs above the line, and open tabs below it.",
        showsLessons: true,
        showsSplit: false,
        nextName: "splitView");

    /// Chapter 2: viewing pages side by side, focusing and rearranging split cards.
    public static readonly GuideChapter SplitView = new(
        name: "splitView",
        number: 2,
        pickerTitle: "Split View",
        title: "Split View",
        introduction: "View pages side by side, change focus, and rearrange cards.",
        showsLessons: false,
        showsSplit: true,
        nextName: null);

    /// Every chapter, in the order the guide teaches them.
    public static IReadOnlyList<GuideChapter> All { get; } = [Tabs, SplitView];

    #endregion

    #region Variables

    /// The chapter's stable spelling, used for lookup and test identifiers.
    public string Name { get; }

    /// The chapter's place in the guide, counted from one.
    public int Number { get; }

    /// The chapter's short name in the chapter picker.
    [Localized]
    public string PickerTitle { get; }

    /// The chapter's full heading above its introduction.
    [Localized]
    public string Title { get; }

    /// The short introduction under the chapter's heading.
    [Localized]
    public string Introduction { get; }

    /// Whether the chapter teaches lessons in a column beside the practice window.
    public bool ShowsLessons { get; }

    /// Whether the practice window shows a Split View; arriving at such a
    /// chapter starts the practice over, so its split begins from the example tabs.
    public bool ShowsSplit { get; }

    /// The `Name` of the chapter that follows this one, or null on the last chapter.
    public string? NextName { get; }

    #endregion

    #region Constructors

    private GuideChapter(string name, int number, string pickerTitle, string title, string introduction,
        bool showsLessons, bool showsSplit, string? nextName) {
        Name = name;
        Number = number;
        PickerTitle = pickerTitle;
        Title = title;
        Introduction = introduction;
        ShowsLessons = showsLessons;
        ShowsSplit = showsSplit;
        NextName = nextName;
    }

    #endregion

    #region Actions - Lookup

    /// The chapter with spelling `name`, or null when none matches.
    public static GuideChapter? Named(string? name) => All.FirstOrDefault(chapter => chapter.Name == name);

    /// The chapter that follows this one, or null on the last chapter.
    public GuideChapter? Next() => Named(NextName);

    #endregion
}
