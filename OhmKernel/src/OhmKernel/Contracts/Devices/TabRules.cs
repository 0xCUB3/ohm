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
    /// off screen longest whenever a page becomes live. Null keeps every
    /// page. Pages memory pressure may not take, such
    /// as those a window shows or that run media, stay beyond it.
    internal int? LivePageBudget { get; }

    /// How long a hidden tab may stay idle on each engine before the core
    /// wakes the host to unload it. Null leaves pages loaded indefinitely.
    internal Func<EngineKind, TimeSpan>? IdleUnloadAfter { get; }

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
        Func<EngineKind, TimeSpan>? idleUnloadAfter = null) {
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

    /// Allow one live page per 3 GiB, with room for eight on smaller Macs
    /// and a ceiling of twelve even on machines with ample memory.
    internal static int LivePagesFor(long memory) => (int)Math.Clamp(memory / (3L << 30), 8, 12);

    #endregion
}
