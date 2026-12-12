using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The Spaces the Ohm browser-data file at `Path` holds, as an import brings
/// them, without importing anything: each Space with its tabs, folders,
/// splits, archive and history, every identity new. The platform holds any
/// access the file needs while the core reads it, and asks away from the main
/// thread. The system's Open dialog may give the path as a file URL.
///
/// Refused with `FileUnreadable` for a file that cannot be read,
/// `ArchiveTooLarge` for one past the limit, `NotAnArchive` for a file that is
/// not Ohm browser data, `UnsupportedArchiveVersion` for one a newer Ohm
/// wrote, and `ArchiveInvalid` for one holding anything Ohm would not keep.
public sealed record ReadArchive(string Path) : Query<ImportedSpaces> {
    #region Variables

    /// It reads files, not what the app holds.
    internal override bool AnsweredUnderLock => false;

    #endregion

    #region Actions - Answering

    internal override ImportedSpaces Answer(OhmApp app) {
        var contents = ImportFile.Read(LocalPath(), BrowserDataFile.MaximumBytes, new ArchiveTooLarge(), new FileUnreadable());
        var now = app.Portability.Clock.Now;
        return new([.. BrowserDataFile.Read(contents).Select(space => space.Materialize(app.Portability.Ids, now))], [], []);
    }

    private string LocalPath() {
        if (!Path.StartsWith("file:", StringComparison.OrdinalIgnoreCase)) return Path;
        if (!Uri.TryCreate(Path, UriKind.Absolute, out var file) || !file.IsFile
            || file.Query.Length != 0 || file.Fragment.Length != 0)
            throw new Rejected(new FileUnreadable());
        return file.LocalPath;
    }

    #endregion
}
