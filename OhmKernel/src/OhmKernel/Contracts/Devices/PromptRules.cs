namespace OhmKernel.Contracts;

/// How a platform owns page prompts and handles site permission requests.
internal sealed class PromptRules {
    #region Variables

    /// Whether a page's question that can no longer be answered where it was
    /// asked is refused: once its page moves to another window or Space, the
    /// engine still waiting hears the question's refusal; once the window it
    /// belongs to closes while its page lives on, the same; and once its
    /// engine's binding retires, it settles, since no engine waits. True on
    /// Windows, whose questions belong to the window and Space that show them
    /// (`WindowPromptQueue`). False on the Mac, iPhone and iPad, where a
    /// question follows its page wherever it lives and waits as it always has:
    /// `BrowserPage.dialogWindow` attaches it to the page's window wherever
    /// that is (`OhmMac/Infrastructure/Pages/BrowserPage+Prompts.swift:52-55`),
    /// and only the core's `PromptSettled` closes it
    /// (`OhmShared/Application/BrowserPrompts/BrowserPromptDismissal.swift:3-7`).
    /// The core's own rule, which no platform reads.
    internal bool RefusesStrandedPagePrompts { get; }

    /// Whether a question is answered only from the window that shows it,
    /// and an extension installs only through a review a window shows: an
    /// answer or a cancel that reaches the core bare, rather than inside
    /// `AnswerWindowPrompt` or as `CancelExtensionReview`, is refused, and so
    /// is `InstallExtension`, whose way in is `BeginExtensionReview`. True on
    /// Windows, whose interface answers what its window's `WindowPromptQueue`
    /// lists. False on the Mac, iPhone and iPad, which send the bare answers
    /// and installs: `AnswerScriptDialog`
    /// (`OhmMac/Infrastructure/Pages/BrowserPage+Prompts.swift:23`),
    /// `AnswerAuthentication` and `AnswerPermission`
    /// (`OhmShared/Infrastructure/Pages/PlatformPage+Prompts.swift:13,21,40-41`),
    /// `AnswerDownloadApproval` (`OhmShared/Infrastructure/Downloads/DownloadPrompts.swift:101`),
    /// `AnswerDownloadDestination`
    /// (`OhmShared/Infrastructure/Downloads/BrowserDownloadDestinationChosen.swift:15`),
    /// and `InstallExtension`, `AnswerExtensionInstall` and `CancelExtensionInstall`
    /// (`OhmEngines/Chromium/Apple/Extensions/ChromiumExtensionStore.swift:592,637,682,695`).
    /// The core's own rule, which no platform reads.
    internal bool AnswersOnlyThroughWindows { get; }

    /// Describes the denial that closes a waiting permission and marks Allow as prominent.
    /// True on Windows, which reads the core's prompt queue. False on the Apple
    /// platforms, whose own presenters handle this. The core's own rule.
    internal bool DescribesPermissionDismissal { get; }

    /// Whether the waiting permission shows the whole, cleaned origin within
    /// SiteOrigin's bounds. True on Windows, whose panel wraps the address.
    /// Apple presentations keep their own formatting. The core's own rule.
    internal bool ShowsFullPermissionOrigins { get; }

    /// Keeps an unremembered denial one-time even if a persistent block was
    /// saved while the request waited. True on Windows, which uses a one-time
    /// denial to dismiss its request. The core's own rule.
    internal bool HonorsOneTimeDenials { get; }

    /// Whether the host offers external-application navigation through the core's question.
    internal bool HandlesExternalApplications { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal PromptRules(
        bool refusesStrandedPagePrompts,
        bool answersOnlyThroughWindows,
        bool describesPermissionDismissal,
        bool showsFullPermissionOrigins,
        bool honorsOneTimeDenials,
        bool handlesExternalApplications) {
        RefusesStrandedPagePrompts = refusesStrandedPagePrompts;
        AnswersOnlyThroughWindows = answersOnlyThroughWindows;
        DescribesPermissionDismissal = describesPermissionDismissal;
        ShowsFullPermissionOrigins = showsFullPermissionOrigins;
        HonorsOneTimeDenials = honorsOneTimeDenials;
        HandlesExternalApplications = handlesExternalApplications;
    }

    #endregion
}
