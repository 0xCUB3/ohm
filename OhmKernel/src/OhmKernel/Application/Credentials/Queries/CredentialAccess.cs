using OhmKernel.Application;
using OhmKernel.Domain;

namespace OhmKernel.Contracts;

/// Whether the passwords of the Space `SpaceId` serve `Use`, for a page of
/// `Origin` when it names one, and the Spaces whose vaults hold them: the
/// group's primary, which keeps its new passwords, then its Sub-Spaces, or the
/// Space alone. A private window refuses a save, an off password manager a
/// fill or a save, a page without HTTPS either, and a site the person asked
/// never to save for an offer to save, in that order. Refused with
/// `UnknownSpace` for a Space that is not there.
public sealed record CredentialAccess(Guid WorkspaceId, Guid SpaceId, CredentialUse Use, CredentialOrigin? Origin = null)
    : Query<CredentialAccessAnswer> {
    #region Actions - Answering

    internal override CredentialAccessAnswer Answer(OhmApp app) {
        var authority = app.Device.Workspace(WorkspaceId);
        var session = authority.Current;
        var space = session.KnownSpace(SpaceId);
        IReadOnlyList<Guid> vaults = session.GroupOf(space.Id) is { } group ? [.. group.Members.Select(member => member.Id)] : [space.Id];
        return new(Refusal(space, session.Spaces, authority.IsPrivateBrowsing), vaults);
    }

    /// Why `space` refuses the use, or null when it allows it. A site excluded in
    /// any of the workspace's `spaces` is excluded in all: the passwords are shared.
    private CredentialRefusal? Refusal(SpaceState space, IReadOnlyList<SpaceState> spaces, bool isPrivate) {
        if (Use.RefusedInPrivate && isPrivate) return CredentialRefusal.PrivateBrowsing;
        if (!Use.NeedsManager) return null;
        if (!space.Settings.CredentialPreferences.IsEnabled) return CredentialRefusal.ManagerOff;
        if (Origin is { IsSecure: false }) return CredentialRefusal.InsecureOrigin;
        return Use.OffersSave && Origin is { } site && spaces.Any(shown => shown.Settings.CredentialPreferences.NeverSaves(site))
            ? CredentialRefusal.NeverSaved : null;
    }

    #endregion
}
