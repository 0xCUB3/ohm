namespace OhmKernel.Contracts;

/// The fixed words the Getting Started guide and its practice window show
/// outside the chapter, lesson, action and document sets: headings, navigation
/// buttons, accessible names and Split View practice prompts. Each member's
/// `Text` is the Mac's String Catalog key for the same words where the Mac
/// shows them, so both platforms read one translation. A label travels as its
/// index in `All`, so `All` is append-only.
public sealed class GuideLabel {
    #region Static Variables

    /// The guide's title in its masthead, as `BrowserGettingStartedView` names it.
    public static readonly GuideLabel Title = new(name: "title", text: "Getting Started");

    /// The masthead button that starts the practice over, as `BrowserGettingStartedView` labels it.
    public static readonly GuideLabel ResetPractice = new(name: "resetPractice", text: "Reset practice");

    /// What assistive technologies call the chapter picker tablist.
    public static readonly GuideLabel Chapters = new(name: "chapters", text: "Chapters");

    /// The short eyebrow shown beside the lesson counter in the desktop guide.
    public static readonly GuideLabel TryIt = new(name: "tryIt", text: "Try it");

    /// The button that advances to the next lesson, as `BrowserGettingStartedView` labels it.
    public static readonly GuideLabel Next = new(name: "next", text: "Next");

    /// The button on the last lesson that moves into the Split View chapter.
    public static readonly GuideLabel TrySplitView = new(name: "trySplitView", text: "Try Split View");

    /// The button that returns to the previous lesson in the touch guide.
    public static readonly GuideLabel Previous = new(name: "previous", text: "Previous");

    /// The button on the last lesson of the touch guide that resets the practice.
    public static readonly GuideLabel PracticeAgain = new(name: "practiceAgain", text: "Practice again");

    /// The footer button that advances to the following chapter.
    public static readonly GuideLabel NextChapter = new(name: "nextChapter", text: "Next chapter");

    /// The footer note explaining that edits stay inside the practice Space.
    public static readonly GuideLabel PracticeIsolationNote = new(name: "practiceIsolationNote",
        text: "Practice changes affect only this example Space.");

    /// The touch guide's note explaining that edits stay inside the practice Space.
    public static readonly GuideLabel TouchPracticeIsolationNote = new(name: "touchPracticeIsolationNote",
        text: "Practice uses an example Space. Your tabs are unchanged.");

    /// The footer note on the final chapter explaining where the guide stays.
    public static readonly GuideLabel StaysInSavedTabs = new(name: "staysInSavedTabs",
        text: "This guide stays in your Saved tabs.");

    /// The title centered in the practice window's chrome bar.
    public static readonly GuideLabel PracticeWindowTitle = new(name: "practiceWindowTitle", text: "Practice window");

    /// The app mark word at the trailing end of the practice window's chrome bar.
    public static readonly GuideLabel BrandName = new(name: "brandName", text: "Ohm");

    /// The practice Space's heading in its sidebar header.
    public static readonly GuideLabel PracticeSpaceTitle = new(name: "practiceSpaceTitle", text: "Practice");

    /// The practice Space's subtitle under its heading in the sidebar header.
    public static readonly GuideLabel PracticeSpaceSubtitle = new(name: "practiceSpaceSubtitle",
        text: "Your example Space");

    /// The accessible label for the practice Space's action menu in the touch guide.
    public static readonly GuideLabel PracticeSpaceActions = new(name: "practiceSpaceActions",
        text: "Practice Space actions");

    /// The empty-state heading when every open practice tab has been cleared.
    public static readonly GuideLabel OpenTabsClearedTitle = new(name: "openTabsClearedTitle",
        text: "Open tabs cleared");

    /// The empty-state description under `OpenTabsClearedTitle`.
    public static readonly GuideLabel OpenTabsClearedDetail = new(name: "openTabsClearedDetail",
        text: "Your pinned and saved tabs are still in the sidebar.");

    /// The subtle footer label on a practice document outside Split View.
    public static readonly GuideLabel ExamplePageLabel = new(name: "examplePageLabel", text: "Example page");

    /// The subtle footer label on a practice document during Split View practice.
    public static readonly GuideLabel SplitViewPracticeLabel = new(name: "splitViewPracticeLabel",
        text: "Split View practice");

    /// First item in the Packing list sample document.
    public static readonly GuideLabel WalkingShoes = new(name: "walkingShoes", text: "Walking shoes");

    /// Second item in the Packing list sample document.
    public static readonly GuideLabel WaterBottle = new(name: "waterBottle", text: "Water bottle");

    /// Third item in the Packing list sample document.
    public static readonly GuideLabel TrailMap = new(name: "trailMap", text: "Trail map");

    /// Heading on the Split View practice card before a second tab joins the split.
    public static readonly GuideLabel SplitPromptTitle = new(name: "splitPromptTitle", text: "Drag another tab here");

    /// Explanation under `SplitPromptTitle`.
    public static readonly GuideLabel SplitPromptDetail = new(name: "splitPromptDetail",
        text: "Drag Packing list from the sidebar onto this page. Or right-click it and choose Split with Current Tab.");

    /// Heading on the Packing list card once Split View holds two cards.
    public static readonly GuideLabel SplitRearrangeTitle = new(name: "splitRearrangeTitle", text: "Rearrange cards");

    /// Detail under `SplitRearrangeTitle` on platforms that support Shift+Command card dragging.
    public static readonly GuideLabel SplitRearrangeDetailWithDrag = new(name: "splitRearrangeDetailWithDrag",
        text: "Move this card to either side. Hold ⇧⌘, then click and drag a card to move it in the browser.");

    /// Detail under `SplitRearrangeTitle` on platforms without Shift+Command card dragging.
    public static readonly GuideLabel SplitRearrangeDetail = new(name: "splitRearrangeDetail",
        text: "Move this card to either side.");

    /// Button moving the focused split card one slot to the left.
    public static readonly GuideLabel MoveLeft = new(name: "moveLeft", text: "Move left");

    /// Button moving the focused split card one slot to the right.
    public static readonly GuideLabel MoveRight = new(name: "moveRight", text: "Move right");

    /// Shortcut hint under the rearrange buttons, formatted with left and right shortcuts.
    public static readonly GuideLabel SplitMoveShortcut = new(name: "splitMoveShortcut",
        text: "%@ / %@ moves the focused card.");

    /// Heading on the non-Packing card once Split View holds two cards.
    public static readonly GuideLabel SplitFocusTitle = new(name: "splitFocusTitle", text: "Choose the focused card");

    /// Detail under `SplitFocusTitle`.
    public static readonly GuideLabel SplitFocusDetail = new(name: "splitFocusDetail",
        text: "Click either card. Its border shows which page receives your keyboard commands.");

    /// Button that focuses the card on which it appears.
    public static readonly GuideLabel FocusThisCard = new(name: "focusThisCard", text: "Focus this card");

    /// Shortcut hint under `FocusThisCard`, formatted with previous and next shortcuts.
    public static readonly GuideLabel SplitFocusShortcut = new(name: "splitFocusShortcut",
        text: "%@ / %@ focuses the previous or next card.");

    /// Footnote under the focus card naming the real Split View setting in Settings → Tabs.
    public static readonly GuideLabel SplitHoverNote = new(name: "splitHoverNote",
        text: "To focus by hovering, turn on Focus follows pointer under Split View in Settings → Tabs. Shortcuts can also be changed in Settings.");

    /// Fallback notice text when a practice action's refusal carries no message of its own.
    public static readonly GuideLabel UnexplainedFailure = new(name: "unexplainedFailure",
        text: "Ohm couldn’t complete that. Try again.");

    /// Every label of the Getting Started guide, in append-only order.
    public static IReadOnlyList<GuideLabel> All { get; } = [
        Title, ResetPractice, Chapters, TryIt, Next, TrySplitView, Previous, PracticeAgain, NextChapter,
        PracticeIsolationNote, TouchPracticeIsolationNote, StaysInSavedTabs, PracticeWindowTitle, BrandName,
        PracticeSpaceTitle, PracticeSpaceSubtitle, PracticeSpaceActions, OpenTabsClearedTitle, OpenTabsClearedDetail,
        ExamplePageLabel, SplitViewPracticeLabel, WalkingShoes, WaterBottle, TrailMap, SplitPromptTitle,
        SplitPromptDetail, SplitRearrangeTitle, SplitRearrangeDetailWithDrag, SplitRearrangeDetail, MoveLeft, MoveRight,
        SplitMoveShortcut, SplitFocusTitle, SplitFocusDetail, FocusThisCard, SplitFocusShortcut, SplitHoverNote,
        UnexplainedFailure
    ];

    #endregion

    #region Variables

    /// The label's stable spelling, used for lookup.
    public string Name { get; }

    /// The English words, which are also their catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private GuideLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label with spelling `name`, or null when none matches.
    public static GuideLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
