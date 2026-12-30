using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Reads a Safari export ZIP or bookmark HTML file into a new Space without
/// changing the workspace. The platform holds access to the path or file URL
/// while asking off the main thread, then commits with ImportSpaces.
public sealed record ReadSafariExport(string Path) : Query<ImportedSpaces> {
    #region Variables

    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override ImportedSpaces Answer(OhmApp app) =>
        SafariExport.Read(ImportFile.LocalPath(Path), app.Portability.Ids, app.Portability.Clock.Now);

    #endregion
}
