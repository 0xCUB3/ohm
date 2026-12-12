using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Lists profiles for the installed browser the person asked to import from.
public sealed record InstalledImportProfiles(ImportSource Source) : Query<IReadOnlyList<InstalledImportProfile>> {
    #region Variables

    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override IReadOnlyList<InstalledImportProfile> Answer(OhmApp app) =>
        [.. app.Portability.Installed.Profiles(InstalledBrowser.Of(Source)).Select(profile => new InstalledImportProfile(profile.Id, profile.Profile.Name))];

    #endregion
}
