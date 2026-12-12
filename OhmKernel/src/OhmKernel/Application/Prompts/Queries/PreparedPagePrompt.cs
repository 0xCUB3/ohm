using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Prepares a question already delivered to an Apple page presenter. The
/// question follows its live page, including while its window is closed.
/// If the owner's Space is unavailable, the native presenter uses its own words.
public sealed record PreparedPagePrompt(Guid PageId, Guid PromptId) : Query<PromptSurface> {
    #region Actions - Answering

    internal override PromptSurface Answer(OhmApp app) {
        var prompt = app.Prompts.Prompt(PromptId);
        if (prompt.Owner is not { } owner || owner.PageId != PageId
            || app.Pages.Hosted(PageId) is not { } page || !owner.StillHolds(page)
            || !ReferenceEquals(prompt.Engine, page.Engine) || prompt.Engine.IsRetired)
            throw new Rejected(new UnknownPrompt(PromptId));

        var device = app.Device;
        var window = device.OpenWindow(owner.WindowId);
        if (window is null && device.Platform.Prompts.RefusesStrandedPagePrompts)
            throw new Rejected(new WindowNotOpen(owner.WindowId));
        if ((window is not null && window.WorkspaceId != owner.WorkspaceId)
            || PromptContext.AccessibleSpace(device, owner.WorkspaceId, owner.SpaceId) is not { } space)
            throw new Rejected(new UnknownPrompt(PromptId));

        return prompt.Describe(new PromptContext(PromptId, owner, space.Settings.Name, prompt.Address, device.Platform));
    }

    #endregion
}
