using OhmKernel.Application;

namespace OhmKernel.Contracts;

#region Types

/// What the host can do with a navigation it intercepted. A question must be
/// answered before it can proceed. A grant may include a choice to remember.
public sealed record ExternalApplicationPlan(bool Opens, ExternalApplicationPrompt? Prompt, DecideSitePermission? Remember);

/// The host shows this question in the window that owns the source document.
public sealed record ExternalApplicationPrompt(PromptText Title, PromptText Detail, IReadOnlyList<ExternalApplicationButton> Buttons);

public sealed record ExternalApplicationButton(PromptText Title, ExternalApplicationChoice Choice, bool IsDefault, bool AnswersEscape);

#endregion

/// Decides if a page may open an external application, and describes the
/// Mac's question when its Space has no matching site and scheme choice.
public sealed record ExternalApplicationHandoff(Guid WindowId, Guid PageId, Guid SpaceId, SiteOrigin Origin,
    string Destination, ExternalApplicationChoice? Choice) : Query<ExternalApplicationPlan> {
    #region Static Variables

    private static readonly ExternalApplicationPlan Declined = new(Opens: false, Prompt: null, Remember: null);

    #endregion

    #region Actions - Answering

    internal override ExternalApplicationPlan Answer(OhmApp app) {
        if (!app.Device.Platform.Prompts.HandlesExternalApplications || Choice is { Grants: false } ||
            !Origin.IsValid || !Uri.TryCreate(Destination, UriKind.Absolute, out var url) ||
            UrlScheme.DispositionOf(url.Scheme, isAppInitiated: false) != ExternalSchemeDisposition.HandOff ||
            app.Prompts.Asking(PageId) is not { } page || page.SpaceId != SpaceId || !Shows(app, page) ||
            PromptContext.AccessibleSpace(app.Device, page.WorkspaceId, SpaceId) is not { } space)
            return Declined;

        var permission = SitePermission.ExternalApplications;
        var decision = app.Device.Answer(new SiteDecision(SpaceId, Origin, permission, url.Scheme)).Decision;
        if (decision.Denies) return Declined;
        if (decision.Grants) return new(Opens: true, Prompt: null, Remember: null);
        if (Choice is null) return new(Opens: false, Describe(url, space.Settings.Name), Remember: null);
        var remember = Choice.Remembers
            ? new DecideSitePermission(SpaceId, Origin, permission, url.Scheme, SitePermissionDecision.GrantPersistently)
            : null;
        return new(Opens: true, Prompt: null, remember);
    }

    /// A transient Quick Window carries its native frame ID. The browser
    /// window may show a shared tab's page even when another window owns it.
    private bool Shows(OhmApp app, Page page) =>
        page.QuickWindowFrameId is { } quick ? WindowId == quick
            : app.Device.OnScreen(WindowId) is { } screen && screen.WorkspaceId == page.WorkspaceId &&
                (page.TabId is { } tab ? screen.TabIds.Contains(tab) : page.WindowId == WindowId);

    /// As in BrowserDialogPresenter, a host stands for a hierarchical URL and
    /// a hostless destination shows its path without the query or fragment.
    private ExternalApplicationPrompt Describe(Uri url, string spaceName) {
        var path = Destination[(Destination.IndexOf(':') + 1)..];
        var suffix = path.AsSpan().IndexOfAny('?', '#');
        if (suffix >= 0) path = path[..suffix];
        var destination = path.StartsWith("//", StringComparison.Ordinal) && url.Host.Length > 0
            ? $"{url.Scheme}://{url.IdnHost}" : $"{url.Scheme}:{path}";
        var space = new PromptLiteralText(spaceName);
        return new(
            PromptLabel.ExternalApplicationQuestion.Naming(PromptLiteral.Origin.Text(url.Scheme)),
            PromptLabel.ExternalApplicationScope.Pairing(
                PromptLabel.ExternalApplicationDestination.Pairing(PromptLiteral.Host.Text(Origin.Host), PromptLiteral.Host.Text(destination)),
                space),
            [
                new(PromptLabel.OpenExternalApplication.Plain(), ExternalApplicationChoice.Open, IsDefault: true, AnswersEscape: false),
                new(PromptLabel.RememberExternalApplication.Naming(space), ExternalApplicationChoice.AlwaysAllow, IsDefault: false,
                    AnswersEscape: false),
                new(PromptLabel.Cancel.Plain(), ExternalApplicationChoice.Cancel, IsDefault: false, AnswersEscape: true)
            ]);
    }

    #endregion
}
