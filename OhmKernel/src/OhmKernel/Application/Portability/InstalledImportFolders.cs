using OhmKernel.Contracts;

namespace OhmKernel.Application;

#region Types

/// A known application data location and, for a packaged install, the package family to look for.
internal sealed record InstalledImportLocation(Environment.SpecialFolder Root, string Path, string? PackagePattern = null);

#endregion

/// The folders this host lets setup look for. No folder is examined until setup asks.
internal sealed class InstalledImportFolders(string? local, string? roaming, string? isolationBoundary = null, string? home = null) {
    #region Actions - Composition

    /// An isolated native process can only import from fixtures under its Ohm storage directory.
    internal static InstalledImportFolders For(AppConfiguration configuration) {
        if (!configuration.Platform.Setup.UsesInstalledImportFolders) return new(null, null);
        if (Environment.GetEnvironmentVariable("OHM_ISOLATED_SESSION") == "1") {
            if (configuration.StorageDirectory is not { } storage) return new(null, null);
            var fixtures = Path.Combine(storage, "ImportFixtures");
            return configuration.Platform == DevicePlatform.Desktop
                ? new(null, null, storage, Path.Combine(fixtures, "Home"))
                : new(Path.Combine(fixtures, "Local"), Path.Combine(fixtures, "Roaming"), storage);
        }
        if (OperatingSystem.IsMacOS())
            return configuration.Platform == DevicePlatform.Desktop
                ? new(null, null, home: Environment.GetFolderPath(Environment.SpecialFolder.UserProfile, Environment.SpecialFolderOption.DoNotVerify))
                : new(null, null);
        if (!OperatingSystem.IsWindows()) return new(null, null);
        return new(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolderOption.DoNotVerify),
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData, Environment.SpecialFolderOption.DoNotVerify));
    }

    #endregion

    #region Actions - Finding

    /// The known sources with a data folder. This does not open files or look inside a profile.
    internal IReadOnlyList<ImportSource> Sources() =>
        [.. InstalledBrowser.All.Where(browser => Folders(browser).Any()).Select(browser => browser.Source)];

    /// The profiles in the configured folders of the browser the person chose.
    internal IEnumerable<(string Id, ImportProfile Profile, string Boundary)> Profiles(InstalledBrowser browser) {
        foreach (var (key, folder, boundary) in Folders(browser)) {
            foreach (var profile in browser.FindProfiles(folder))
                yield return ($"{key}:{profile.Id}", profile, boundary);
        }
    }

    private IEnumerable<(string Key, ImportFolder Folder, string Boundary)> Folders(InstalledBrowser browser) {
        for (int index = 0; index < browser.WindowsLocations.Count; index++) {
            var location = browser.WindowsLocations[index];
            var path = location.Root == Environment.SpecialFolder.LocalApplicationData ? local : roaming;
            if (string.IsNullOrEmpty(path)) continue;
            var boundary = isolationBoundary ?? path;
            var root = new ImportFolder(path, boundary);
            var parents = location.PackagePattern is { } pattern ? root.Child("Packages").Folders(pattern) : [root];
            foreach (var parent in parents) {
                var folder = parent.Child(location.Path);
                if (folder.Exists) yield return ($"{index}:{parent.Name}", folder, boundary);
            }
        }
        if (string.IsNullOrEmpty(home)) yield break;
        var homeBoundary = isolationBoundary ?? home;
        var homeRoot = new ImportFolder(home, homeBoundary);
        for (int index = 0; index < browser.MacLocations.Count; index++) {
            var folder = homeRoot.Child(browser.MacLocations[index].Path);
            if (folder.Exists) yield return ($"mac:{index}:{homeRoot.Name}", folder, homeBoundary);
        }
    }

    #endregion
}
