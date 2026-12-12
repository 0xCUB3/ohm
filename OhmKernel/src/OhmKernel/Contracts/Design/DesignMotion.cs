namespace OhmKernel.Contracts;

/// Shared motion roles for Ohm-authored transitions: spring parameters
/// (visual duration in milliseconds and bounce) or timed curve durations and
/// easing curves. Each platform renders these parameters with its native
/// animation system. `All` is append-only.
public sealed class DesignMotion {
    #region Static Variables

    /// Starting scale for a card, preview or control that grows into view in place.
    public const double EntranceScale = 0.8;

    /// The scale a filled Ohm button draws while pressed.
    public const double ButtonPressedScale = 0.975;

    /// The scale of the sidebar's jump button when it is out of view.
    public const double SidebarScrollBubbleHiddenScale = 0.5;

    /// How much of the visible list the sidebar's jump button advances.
    public const double SidebarScrollPageShare = 0.85;

    /// How long the sidebar scroll affordance stays hidden when scrolling ends.
    public const int SidebarScrollIdleMilliseconds = 600;

    /// Scale of a sidebar row when it lifts away from its list.
    public const double SidebarLiftScale = 1.04;

    /// Seconds between the audio visualizer's measured poses.
    public const double EqualizerMeasureSeconds = 1.0 / 15;

    /// Seconds in the audio visualizer's fallback cycle.
    public const double EqualizerCycleSeconds = 2.4;

    /// Poses in the audio visualizer's fallback cycle.
    public const int EqualizerCyclePoses = 8;

    /// Reference length in milliseconds of the sidebar reveal slide against
    /// which sidebar-slide motions scale from `AppearanceNumber.SidebarSlideLength`.
    public const int SidebarSlideStandardMilliseconds = 180;

    /// The hold before a keyboard Space change lets an undocked sidebar retreat.
    public const int SpaceShortcutSidebarHoldMilliseconds = 1200;

    /// How long the pointer rests on a row before the first preview appears.
    public const int PreviewRestMilliseconds = 500;

    /// How long the pointer rests on the next row before a visible preview moves.
    public const int PreviewMoveMilliseconds = 120;

    /// How long a visible preview waits while the pointer aims to enter it.
    public const int PreviewAimMilliseconds = 350;

    /// How long a preview stays after the pointer leaves its row and card.
    public const int PreviewLeaveMilliseconds = 150;

    /// Desktop pointer dwell before opening a submenu.
    public const int SubmenuRestMilliseconds = 180;

    /// Desktop pointer dwell while crossing rows toward an open submenu.
    public const int SubmenuAimMilliseconds = 350;

    /// The control points of the measured SpacePagerSettlement curve.
    public const double SpacePagerFirstControlX = 0.27;
    public const double SpacePagerFirstControlY = 1;
    public const double SpacePagerSecondControlX = 0.18;
    public const double SpacePagerSecondControlY = 1;

    /// Default bounce of SwiftUI's snappy spring preset.
    public const double SnappyBounce = 0.15;

    /// Default bounce of SwiftUI's smooth (critically damped) spring preset.
    public const double SmoothBounce = 0;

    /// A control acknowledging a press.
    public static readonly DesignMotion Press = new(
        name: "press", durationMilliseconds: 100, ease: DesignMotionEase.EaseOut);

    /// Hover and selection changes on compact interactive surfaces.
    public static readonly DesignMotion Surface = new(
        name: "surface", durationMilliseconds: 100, ease: DesignMotionEase.EaseInOut);

    /// Hover feedback for sidebar rows.
    public static readonly DesignMotion Hover = new(
        name: "hover", durationMilliseconds: 100, ease: DesignMotionEase.EaseInOut);

    /// Choosing one of a few, such as a color wheel's handle, and controls coming with it.
    public static readonly DesignMotion Selection = new(
        name: "selection", durationMilliseconds: 150, ease: DesignMotionEase.EaseInOut);

    /// A color popping in or out, or springing to where it was put.
    public static readonly DesignMotion ColorPop = new(
        name: "colorPop", durationMilliseconds: 300, bounce: 0.3);

    /// Advancing or retreating a step in a multi-step flow.
    public static readonly DesignMotion Step = new(
        name: "step", durationMilliseconds: 220, bounce: SnappyBounce);

    /// Inserting, removing, or reordering items in a collection.
    public static readonly DesignMotion Collection = new(
        name: "collection", durationMilliseconds: 170, bounce: SnappyBounce);

    /// Morphing the content represented by an active drag preview.
    public static readonly DesignMotion DragPreview = new(
        name: "dragPreview", durationMilliseconds: 140, bounce: SmoothBounce);

    /// Rows making room or closing up as a row comes or goes.
    public static readonly DesignMotion DragSource = new(
        name: "dragSource", durationMilliseconds: 150, bounce: SnappyBounce);

    /// Selecting a destination or changing a window's browsing mode.
    public static readonly DesignMotion Navigation = new(
        name: "navigation", durationMilliseconds: 200, bounce: SnappyBounce);

    /// Showing or hiding the app's primary browser chrome.
    public static readonly DesignMotion Chrome = new(
        name: "chrome", durationMilliseconds: 200, bounce: SmoothBounce);

    /// Handing the sidebar surface between its docked and floating placements.
    public static readonly DesignMotion SidebarMorph = new(
        name: "sidebarMorph", durationMilliseconds: 210, bounce: SmoothBounce);

    /// Showing or changing a secondary pane layered over browser chrome.
    public static readonly DesignMotion FloatingPane = new(
        name: "floatingPane", durationMilliseconds: 180, bounce: SmoothBounce);

    /// Sliding the docked sidebar drawer open or closed, scaled by the chosen sidebar slide length.
    public static readonly DesignMotion SidebarDrawer = new(
        name: "sidebarDrawer", durationMilliseconds: 210, bounce: SmoothBounce, scalesWithSidebarSlide: true);

    /// Moving the page aside before a floating sidebar takes its seat, scaled by the chosen sidebar slide length.
    public static readonly DesignMotion SidebarDockApproach = new(
        name: "sidebarDockApproach", durationMilliseconds: 160, bounce: SmoothBounce, scalesWithSidebarSlide: true);

    /// The floating sidebar's short last step into its seat, scaled by the chosen sidebar slide length.
    public static readonly DesignMotion SidebarDockAttachment = new(
        name: "sidebarDockAttachment", durationMilliseconds: 120, bounce: SmoothBounce, scalesWithSidebarSlide: true);

    /// Sliding a hidden sidebar out over the page, scaled by the chosen sidebar slide length.
    public static readonly DesignMotion SidebarReveal = new(
        name: "sidebarReveal", durationMilliseconds: 180, bounce: SmoothBounce, scalesWithSidebarSlide: true);

    /// Letting an undocked sidebar retreat after pointer interaction ends, scaled by the chosen sidebar slide length.
    public static readonly DesignMotion SidebarRetreat = new(
        name: "sidebarRetreat", durationMilliseconds: 220, bounce: SmoothBounce, scalesWithSidebarSlide: true);

    /// Opening a hover tab preview card.
    public static readonly DesignMotion TabPreview = new(
        name: "tabPreview", durationMilliseconds: 220, bounce: 0.12);

    /// Showing or hiding compact toolbars within web content.
    public static readonly DesignMotion Toolbar = new(
        name: "toolbar", durationMilliseconds: 180, bounce: SnappyBounce);

    /// Presenting transient confirmation feedback in browser chrome.
    public static readonly DesignMotion FeedbackPresentation = new(
        name: "feedbackPresentation", durationMilliseconds: 160, bounce: SnappyBounce);

    /// Removing transient feedback or secondary chrome.
    public static readonly DesignMotion Dismissal = new(
        name: "dismissal", durationMilliseconds: 140, ease: DesignMotionEase.EaseOut);

    /// Expanding or collapsing a sidebar disclosure group.
    public static readonly DesignMotion Disclosure = new(
        name: "disclosure", durationMilliseconds: 160, bounce: SnappyBounce);

    /// Settling an interactive horizontal Space swipe.
    public static readonly DesignMotion SpaceSwipe = new(
        name: "spaceSwipe", durationMilliseconds: 280, bounce: SnappyBounce);

    /// Aligning a chosen item within a scrolling picker.
    public static readonly DesignMotion ScrollAlignment = new(
        name: "scrollAlignment", durationMilliseconds: 200, bounce: SnappyBounce);

    /// A change of style, such as Space icons turning into dots.
    public static readonly DesignMotion StyleChange = new(
        name: "styleChange", durationMilliseconds: 250, ease: DesignMotionEase.EaseInOut);

    /// Growing a held link's Peek out of the link on Apple platforms.
    public static readonly DesignMotion PeekEntrance = new(
        name: "peekEntrance", durationMilliseconds: 200, bounce: 0.2);

    /// A Peek coming in on the desktop interface at the default Peek animation time (240 ms).
    public static readonly DesignMotion DesktopPeekEntrance = new(
        name: "desktopPeekEntrance", durationMilliseconds: 240, bounce: 0.2);

    /// Dismissing a Peek card back into browser chrome.
    public static readonly DesignMotion PeekDismissal = new(
        name: "peekDismissal", durationMilliseconds: 160, bounce: SnappyBounce);

    /// A Peek traveling between its source and its resting place, at the default pace.
    public static readonly DesignMotion PeekTravel = new(
        name: "peekTravel", durationMilliseconds: 240, bounce: 0.16);

    /// The scrim arriving behind a Peek in a pointer window.
    public static readonly DesignMotion PeekScrim = new(
        name: "peekScrim", durationMilliseconds: 220, bounce: SmoothBounce);

    /// Updating a favicon-derived palette or comparable content state.
    public static readonly DesignMotion Palette = new(
        name: "palette", durationMilliseconds: 140, ease: DesignMotionEase.EaseInOut);

    /// Contents showing on a surface as it arrives, or clearing as it goes.
    public static readonly DesignMotion ContentReveal = new(
        name: "contentReveal", durationMilliseconds: 120, ease: DesignMotionEase.EaseOut);

    /// The old Space's address and site controls popping out of the address field.
    public static readonly DesignMotion AddressSwapOut = new(
        name: "addressSwapOut", durationMilliseconds: 100, ease: DesignMotionEase.EaseIn);

    /// The new Space's address and site controls popping in, starting as the old ones finish.
    public static readonly DesignMotion AddressSwapIn = new(
        name: "addressSwapIn", durationMilliseconds: 280, bounce: 0.25, delayMilliseconds: 70);

    /// Handing visible content from the start page to a destination page.
    public static readonly DesignMotion ContentNavigation = new(
        name: "contentNavigation", durationMilliseconds: 300, bounce: 0.19);

    /// The archive, history and downloads destinations coming out of the lists button.
    public static readonly DesignMotion UtilityFanReveal = new(
        name: "utilityFanReveal", durationMilliseconds: 300, bounce: 0.05);

    /// Setup's pages sliding from one step to the next.
    public static readonly DesignMotion OnboardingStep = new(
        name: "onboardingStep", durationMilliseconds: 260, bounce: SnappyBounce);

    /// Setup's sheet drawing back from the welcome to the steps.
    public static readonly DesignMotion OnboardingSheet = new(
        name: "onboardingSheet", durationMilliseconds: 400, bounce: SmoothBounce);

    /// The room behind Setup's preview taking the shown Space's look.
    public static readonly DesignMotion OnboardingBackdropChange = new(
        name: "onboardingBackdropChange", durationMilliseconds: 250, ease: DesignMotionEase.EaseInOut);

    /// Setup handing over to the browser window it held back.
    public static readonly DesignMotion OnboardingHandOver = new(
        name: "onboardingHandOver", durationMilliseconds: 320, bounce: SmoothBounce);

    /// Setup's step chips as the walk moves: their color, lift and title.
    public static readonly DesignMotion SetupChips = new(
        name: "setupChips", durationMilliseconds: 450, bounce: SmoothBounce);

    /// The Getting Started guide changing chapter: its lessons coming and going.
    public static readonly DesignMotion GuideChapter = new(
        name: "guideChapter", durationMilliseconds: 200, ease: DesignMotionEase.EaseInOut);

    /// The guide's practice window taking its place for a chapter.
    public static readonly DesignMotion GuideStage = new(
        name: "guideStage", durationMilliseconds: 550, bounce: 0.1);

    /// The edge strip stays visible briefly while its width is adjusted, then fades.
    public static readonly DesignMotion SidebarRevealZonePreview = new(
        name: "sidebarRevealZonePreview", durationMilliseconds: 2500, ease: DesignMotionEase.EaseOut,
        delayMilliseconds: 500);

    /// Updating the determinate loading fill in the address field.
    public static readonly DesignMotion LoadingProgress = new(
        name: "loadingProgress", durationMilliseconds: 180, bounce: SmoothBounce);

    /// Replacing a glyph as the content it represents changes.
    public static readonly DesignMotion ContentState = new(
        name: "contentState", durationMilliseconds: 160, bounce: SnappyBounce);

    /// Fading a control between its states.
    public static readonly DesignMotion ControlState = new(
        name: "controlState", durationMilliseconds: 180, ease: DesignMotionEase.EaseInOut);

    /// Turning the reload glyph away from its resting angle.
    public static readonly DesignMotion ReloadTurnOut = new(
        name: "reloadTurnOut", durationMilliseconds: 120, ease: DesignMotionEase.EaseOut);

    /// Bringing the reload glyph back to rest.
    public static readonly DesignMotion ReloadTurnIn = new(
        name: "reloadTurnIn", durationMilliseconds: 120, ease: DesignMotionEase.EaseIn);

    /// Changing how the selected palette result opens.
    public static readonly DesignMotion PaletteOpening = new(
        name: "paletteOpening", durationMilliseconds: 100, bounce: SnappyBounce);

    /// Revealing or hiding technical details after a navigation failure.
    public static readonly DesignMotion Recovery = new(
        name: "recovery", durationMilliseconds: 140, ease: DesignMotionEase.EaseInOut);

    /// A load must be visible this long before the reload glyph changes to stop.
    public const int StopSymbolDelayMilliseconds = 200;

    /// How long an initial page load runs before its progress line and shimmer appear.
    public const int PageLoadingCueMilliseconds = 180;

    /// Duration of the single shimmer pass across an initial page's backdrop.
    public const int PageLoadingShimmerMilliseconds = 1320;

    /// How long a first committed document can draw without a contentful paint report.
    public const int PageFirstPaintWaitMilliseconds = 800;

    /// The control points of the sidebar preview's drop landing curve.
    public const double SidebarLandingFirstControlX = 0.16;
    public const double SidebarLandingFirstControlY = 0.72;
    public const double SidebarLandingSecondControlX = 0.28;
    public const double SidebarLandingSecondControlY = 1;

    /// The pause before each sweep across the inline address completion.
    public const int CompletionHoldMilliseconds = 2400;

    /// The time the highlight spends crossing the inline address completion.
    public const int CompletionSweepMilliseconds = 1600;

    /// Setup's paper chips responding to hover and press.
    public static readonly DesignMotion SetupChipFeedback = new(
        name: "setupChipFeedback", durationMilliseconds: 150, bounce: SmoothBounce);

    /// The sidebar's jump button fades and moves into or out of view.
    public static readonly DesignMotion SidebarScrollBubble = new(
        name: "sidebarScrollBubble", durationMilliseconds: 200, ease: DesignMotionEase.EaseInOut);

    /// Fading in the document tile before its download flight.
    public static readonly DesignMotion DownloadFlightAppearance = new(
        name: "downloadFlightAppearance", durationMilliseconds: 140, ease: DesignMotionEase.EaseOut);

    /// The document tile's arc toward the Common Lists button.
    public static readonly DesignMotion DownloadFlightTravel = new(
        name: "downloadFlightTravel", durationMilliseconds: 780, ease: DesignMotionEase.EaseInOut,
        delayMilliseconds: 100);

    /// One turn of the progress ring when the download's length is unknown.
    public const int DownloadProgressRevolutionMilliseconds = 1000;

    /// The stagger between destinations coming out of the utility fan.
    public const int UtilityFanStaggerMilliseconds = 45;

    /// Every motion token, in wire tag order.
    public static IReadOnlyList<DesignMotion> All { get; } = [
        Press, Surface, Hover, Selection, ColorPop, Step, Collection, DragPreview, DragSource, Navigation, Chrome,
        SidebarMorph, FloatingPane, SidebarDrawer, SidebarDockApproach, SidebarDockAttachment, SidebarReveal,
        SidebarRetreat, TabPreview, Toolbar, FeedbackPresentation, Dismissal, Disclosure, SpaceSwipe, ScrollAlignment,
        StyleChange, PeekEntrance, DesktopPeekEntrance, PeekDismissal, Palette, ContentReveal, AddressSwapOut,
        AddressSwapIn, ContentNavigation, UtilityFanReveal, OnboardingStep, OnboardingSheet, OnboardingBackdropChange,
        OnboardingHandOver, SetupChips, GuideChapter, GuideStage, SidebarRevealZonePreview,
        LoadingProgress, ContentState, ControlState, ReloadTurnOut, ReloadTurnIn, PaletteOpening, SetupChipFeedback,
        Recovery, SidebarScrollBubble, DownloadFlightAppearance, DownloadFlightTravel, PeekTravel, PeekScrim
    ];

    #endregion

    #region Variables

    /// The token's stable name.
    public string Name { get; }

    /// The fixed duration or spring visual duration, in milliseconds.
    public int DurationMilliseconds { get; }

    /// Spring bounce (0 for critically damped smooth, 0.15 for snappy), or null for an eased curve.
    public double? Bounce { get; }

    /// Easing curve for a timed transition, or null for a spring.
    public DesignMotionEase? Ease { get; }

    /// Delay before the motion starts, in milliseconds, or null when it starts immediately.
    public int? DelayMilliseconds { get; }

    /// Whether the motion scales with the device's chosen sidebar slide length against `SidebarSlideStandardMilliseconds`.
    public bool ScalesWithSidebarSlide { get; }

    #endregion

    #region Constructors

    private DesignMotion(string name, int durationMilliseconds, double? bounce = null, DesignMotionEase? ease = null,
        int? delayMilliseconds = null, bool scalesWithSidebarSlide = false) {
        Name = name;
        DurationMilliseconds = durationMilliseconds;
        Bounce = bounce;
        Ease = ease;
        DelayMilliseconds = delayMilliseconds;
        ScalesWithSidebarSlide = scalesWithSidebarSlide;
    }

    #endregion

    #region Actions - Lookup

    /// The motion token named `name`, or null if none matches.
    public static DesignMotion? Named(string? name) => All.FirstOrDefault(motion => motion.Name == name);

    #endregion
}
