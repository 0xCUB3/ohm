namespace OhmKernel.Contracts;

/// Which tab actions and split view behaviors the platform supports.
internal sealed class TabRules {
    #region Variables

    /// Whether a person chooses where a closed pinned tab opens apart from a
    /// closed saved tab. The core's own rule, which no platform reads.
    internal bool SupportsSeparatePinnedTabClose { get; }

    /// Whether clicking a saved tab's favicon can return it to its saved URL.
    /// The core's own rule, which no platform reads.
    internal bool SupportsFaviconReturnToSavedUrl { get; }

    /// Whether the page of a Split View the pointer moves over can take the
    /// focus. The core's own rule, which no platform reads.
    internal bool SupportsSplitFocusFollowingPointer { get; }

    /// Whether holding a Most Recent Tab shortcut can show the recent tabs to
    /// switch between. The core's own rule, which no platform reads.
    internal bool SupportsRecentTabSwitcher { get; }

    /// Whether a Split View's resized columns keep their proportions when a
    /// column joins, leaves or moves. The core's own rule, which no platform reads.
    internal bool KeepsSplitProportions { get; }

    /// Whether the core prepares dismissals for a shell that sends them directly.
    internal bool PreparesTabDismissal { get; }

    /// Whether the core releases explicitly unloaded and archived tab pages
    /// and keeps the state the engine returns for them.
    internal bool ManagesTabPageResidency { get; }

    /// How many tab pages stay loaded at once before the core unloads those
    /// off screen longest, as memory pressure would, whenever a page becomes
    /// live; null keeps every page. Pages memory pressure may not take, such
    /// as those a window shows or that run media, stay beyond it.
    internal int? LivePageBudget { get; }

    /// How long a tab page may stay off screen before the core unloads it the
    /// next time a page becomes live; null keeps it however long.
    internal TimeSpan? IdleUnloadAfter { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal TabRules(
        bool supportsSeparatePinnedTabClose,
        bool supportsFaviconReturnToSavedUrl,
        bool supportsSplitFocusFollowingPointer,
        bool supportsRecentTabSwitcher,
        bool keepsSplitProportions,
        bool preparesTabDismissal,
        bool managesTabPageResidency,
        int? livePageBudget = null,
        TimeSpan? idleUnloadAfter = null) {
        SupportsSeparatePinnedTabClose = supportsSeparatePinnedTabClose;
        SupportsFaviconReturnToSavedUrl = supportsFaviconReturnToSavedUrl;
        SupportsSplitFocusFollowingPointer = supportsSplitFocusFollowingPointer;
        SupportsRecentTabSwitcher = supportsRecentTabSwitcher;
        KeepsSplitProportions = keepsSplitProportions;
        PreparesTabDismissal = preparesTabDismissal;
        ManagesTabPageResidency = managesTabPageResidency;
        LivePageBudget = livePageBudget;
        IdleUnloadAfter = idleUnloadAfter;
    }

    #endregion

    #region Actions

    /// How many tab pages a computer with `memory` bytes keeps loaded: one for
    /// every 2 GB, and never fewer than eight.
    internal static int LivePagesFor(long memory) => (int)Math.Clamp(memory >> 31, 8, int.MaxValue);

    #endregion
}
