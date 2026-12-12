using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Lists known browser data folders by existence, without examining any profile.
public sealed record InstalledImportSources() : Query<IReadOnlyList<ImportSource>> {
    #region Variables

    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override IReadOnlyList<ImportSource> Answer(OhmApp app) => app.Portability.Installed.Sources();

    #endregion
}
