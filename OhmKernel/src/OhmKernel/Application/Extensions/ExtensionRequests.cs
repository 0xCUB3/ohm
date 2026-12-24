using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// What the core asked one engine to do with its copy of one extension and has
/// not heard back, since the engine began running the profile. While something
/// is asked, a report that repeats the engine's last word is an older answer,
/// and the core asks for one thing at a time, so an engine never answers a
/// request the person has since changed.
internal sealed class ExtensionRequests {
    #region Variables

    public bool Enabled;
    public bool Pinned;
    public bool SiteAccess;
    public bool Removal;
    public bool Install;

    #endregion

    #region Actions - Hearing

    /// Whether the engine, which last said `known`, says something new in
    /// `reported` that the core did not ask for, so the library follows it.
    /// Hearing something new answers what was asked.
    public bool Settles<T>(ref bool asked, T known, T reported) {
        if (EqualityComparer<T>.Default.Equals(known, reported)) return false;
        bool unasked = !asked;
        asked = false;
        return unasked;
    }

    #endregion

    #region Actions - Asking

    /// The person chose `chosen` for the extension whose copy last said
    /// `place`: whatever still differs is asked for again, even where it was
    /// asked before, so a request an engine dropped never holds the choice
    /// back. An install under way goes on.
    public void Renew(ExtensionPlace? place, InstalledExtension chosen, bool isInstalling) {
        Install &= isInstalling;
        if (place is null) return;
        Enabled &= place.Enabled == chosen.Enabled;
        Pinned &= place.Pinned == chosen.Pinned;
        SiteAccess &= Equals(place.SiteAccess, chosen.SiteAccess);
    }

    #endregion
}
