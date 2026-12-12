using System.Text.Json;

namespace OhmKernel.Application;

/// A folder where another browser keeps its data, as an import searches it:
/// its files and folders, without hidden ones or links, and a folder that is
/// missing or unreadable holding nothing.
internal readonly record struct ImportFolder(string Path, string? Boundary = null) {
    #region Static Variables

    private static readonly EnumerationOptions Flat = new() {
        AttributesToSkip = FileAttributes.Hidden | FileAttributes.System | FileAttributes.ReparsePoint,
        IgnoreInaccessible = true
    };

    private static readonly EnumerationOptions Deep = new() {
        AttributesToSkip = FileAttributes.Hidden | FileAttributes.System | FileAttributes.ReparsePoint,
        IgnoreInaccessible = true,
        RecurseSubdirectories = true
    };

    private const long MaximumLocalStateBytes = 16 * 1024 * 1024;

    #endregion

    #region Variables

    /// The name of this folder.
    public string Name => System.IO.Path.GetFileName(System.IO.Path.TrimEndingDirectorySeparator(Path));

    /// Whether the folder exists within its allowed application data root.
    internal bool Exists => Allows(Path) && Directory.Exists(Path);

    #endregion

    #region Actions - Searching

    /// The folder named `name` inside this one.
    public ImportFolder Child(string name) => new(System.IO.Path.Combine(Path, name), Boundary);

    /// The file `name` inside this folder, where it is a file.
    public string? File(string name) {
        string path = System.IO.Path.Combine(Path, name);
        return Allows(path) && System.IO.File.Exists(path) ? path : null;
    }

    /// The folders inside this one, in the order of their names.
    public IReadOnlyList<ImportFolder> Folders(string pattern = "*") {
        if (!Allows(Path)) return [];
        var boundary = Boundary;
        try {
            return [.. Directory.EnumerateDirectories(Path, pattern, Flat).Order(StringComparer.Ordinal)
                .Select(path => new ImportFolder(path, boundary))];
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return [];
        }
    }

    /// The most recently changed file at any depth below this folder whose
    /// name is one of `names` or starts with one of `prefixes`.
    public string? Newest(IReadOnlyCollection<string> names, IReadOnlyCollection<string>? prefixes = null) {
        if (!Allows(Path)) return null;
        try {
            return Directory.EnumerateFiles(Path, "*", Deep)
                .Where(path => {
                    string name = System.IO.Path.GetFileName(path);
                    return names.Contains(name) || (prefixes ?? []).Any(prefix => name.StartsWith(prefix, StringComparison.Ordinal));
                })
                .Order(StringComparer.Ordinal)
                .Select(path => (Path: path, Changed: Changed(path)))
                .Aggregate(((string Path, DateTime Changed)?)null, (newest, file) => newest is null || file.Changed > newest.Value.Changed
                    ? file : newest)?.Path;
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return null;
        }
    }

    /// The files directly inside this folder whose names `named` accepts, the
    /// most recently changed first, and in the order of their names when
    /// changed at once.
    public IReadOnlyList<string> Recent(Func<string, bool> named) {
        ArgumentNullException.ThrowIfNull(named);
        if (!Allows(Path)) return [];
        try {
            return [.. Directory.EnumerateFiles(Path, "*", Flat).Where(path => named(System.IO.Path.GetFileName(path)))
                .Order(StringComparer.Ordinal).OrderByDescending(Changed)];
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return [];
        }
    }

    /// When the file at `path` last changed, or never when that cannot be
    /// read.
    public static DateTime Changed(string path) {
        try {
            return System.IO.File.GetLastWriteTimeUtc(path);
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException) {
            return DateTime.MinValue;
        }
    }

    /// The JSON file `name` inside this folder, or null when it is missing or
    /// not JSON.
    public JsonDocument? Json(string name) {
        if (File(name) is not { } path) return null;
        try {
            if (Boundary is not null && new FileInfo(path).Length > MaximumLocalStateBytes) return null;
            return ImportJson.Parse(System.IO.File.ReadAllBytes(path));
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return null;
        }
    }

    /// A bounded import stays beneath its application data root and does not follow reparse points.
    internal bool Allows(string path) {
        if (Boundary is not { } root) return true;
        try {
            string relative = System.IO.Path.GetRelativePath(root, path);
            if (System.IO.Path.IsPathRooted(relative)) return false;
            string[] parts = relative == "." ? [] : relative.Split(System.IO.Path.DirectorySeparatorChar);
            if (parts.Any(part => part.EndsWith('.') || part.EndsWith(' ') || part.Contains(':'))) return false;
            string current = root;
            if ((System.IO.File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) return false;
            foreach (string part in parts) {
                current = System.IO.Path.Combine(current, part);
                if ((System.IO.File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) return false;
            }
            return true;
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) {
            return false;
        }
    }

    #endregion
}
