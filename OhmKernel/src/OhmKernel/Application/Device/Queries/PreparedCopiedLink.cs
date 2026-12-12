using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The link Ohm hands another app for a page at `Url` titled `Title`, for
/// a platform that copies, shares or drags an address outside a command:
/// the same cleaned address (`LinkToCopy`) and Markdown (`CopiedLink.Of`) a
/// command's `CopiedLink` carries, so no caller writes a second cleaner.
/// Asked once as the copy happens and never held. Answered without the
/// app's lock, as `LinkToCopy` is.
[RefreshedBy(typeof(LinkPreferencesChanged), typeof(FilterListsChanged))]
public sealed record PreparedCopiedLink(string Url, string? Title) : Query<CopiedLink> {
    #region Variables

    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override CopiedLink Answer(OhmApp app) => CopiedLink.FromUrl(app, Url, Title);

    #endregion
}
