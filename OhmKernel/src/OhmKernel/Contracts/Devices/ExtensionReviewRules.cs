namespace OhmKernel.Contracts;

/// How windows list, order and retain extension reviews.
internal sealed class ExtensionReviewRules {
    #region Variables

    /// Keeps an ended install available for the reviewing window to acknowledge.
    /// True on Windows, which reads the core's prompt queue. False on the Apple
    /// platforms, whose own presenters handle this. The core's own rule.
    internal bool KeepsEnded { get; }

    /// Lists installs for the reviewing window across its Spaces, including their consent.
    /// True on Windows, which reads the core's prompt queue. False on the Apple
    /// platforms, whose own presenters handle this. The core's own rule.
    internal bool ListsAcrossSpaces { get; }

    /// Lists a review waiting on consent ahead of older reviews. True on
    /// Windows, whose presenter shows the first review the queue lists.
    internal bool PrioritizesWaiting { get; }

    /// Hides ended reviews while their Space is locked and releases them as
    /// it goes away. True on Windows, which keeps ended reviews in the core.
    internal bool ProtectsEndedReviewSpaces { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal ExtensionReviewRules(
        bool keepsEnded,
        bool listsAcrossSpaces,
        bool prioritizesWaiting,
        bool protectsEndedReviewSpaces) {
        KeepsEnded = keepsEnded;
        ListsAcrossSpaces = listsAcrossSpaces;
        PrioritizesWaiting = prioritizesWaiting;
        ProtectsEndedReviewSpaces = protectsEndedReviewSpaces;
    }

    #endregion
}
