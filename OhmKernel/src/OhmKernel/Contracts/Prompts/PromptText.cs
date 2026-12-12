namespace OhmKernel.Contracts;

/// Text a question waiting on the person shows, which each platform resolves
/// in the person's language: Swift receives a localized `String` and the
/// desktop interface an English `string`. A case's shape says how: words
/// from a fixed set's `[Localized]` property, arguments that are text
/// themselves, or text a page, an engine or the person supplied, shown as it
/// came.
[ContractUnion(ResolvesToText = true)]
public abstract record PromptText;

#region Words

/// Text shown as it is and never translated: a page's message, a server's
/// host or realm, a file's name, a Space's name, or what an extension's
/// manifest says.
public sealed record PromptLiteralText(string Text) : PromptText;

/// Words from `PromptLabel` with no arguments.
public sealed record PromptLabelText(PromptLabel Label) : PromptText;

/// Words from `PromptLabel` that spell `%@` for `Argument`.
public sealed record PromptNamedText(PromptLabel Label, PromptText Argument) : PromptText;

/// Words from `PromptLabel` that spell `%@` twice, for `First` and then `Second`.
public sealed record PromptPairText(PromptLabel Label, PromptText First, PromptText Second) : PromptText;

/// Words from `ExtensionReviewLabel` with no arguments.
public sealed record ExtensionReviewLabelText(ExtensionReviewLabel Label) : PromptText;

/// Words from `ExtensionReviewLabel` that spell `%@` for `Argument`.
public sealed record ExtensionReviewNamedText(ExtensionReviewLabel Label, PromptText Argument) : PromptText;

/// Why the core judged a download dangerous, `DownloadRiskReason.Message`.
public sealed record PromptRiskReasonText(DownloadRiskReason Reason) : PromptText;

/// What a download's engine warned about, `DownloadWarning.ApprovalMessage`.
public sealed record PromptWarningText(DownloadWarning Warning) : PromptText;

/// What a site asks to do, `SitePermission.Question`.
[LocalizedSource(nameof(SitePermission.Question))]
public sealed record PromptPermissionQuestionText(SitePermission Permission) : PromptText;

/// The name of what a site asks for, `SitePermission.Title`.
[LocalizedSource(nameof(SitePermission.Title))]
public sealed record PromptPermissionTitleText(SitePermission Permission) : PromptText;

/// Words from `ExtensionReviewLabel` with two text arguments.
public sealed record PromptWordsWithPairText(ExtensionReviewLabel Label, PromptText First, PromptText Second) : PromptText;

/// Words from `ExtensionReviewLabel` with a count.
public sealed record PromptWordsWithCountText(ExtensionReviewLabel Label, int Count) : PromptText;

#endregion
