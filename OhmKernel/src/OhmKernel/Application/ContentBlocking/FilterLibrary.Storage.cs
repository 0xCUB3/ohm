using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// File persistence and restoration of downloaded filter lists and state for
/// `FilterLibrary`.
internal sealed partial class FilterLibrary {
    #region Actions - Storage

    /// Keeps a download's text, unless the library closed. The caller holds
    /// the lock.
    private void WriteText(string name, byte[] bytes) {
        if (folder is null) heldTexts[name] = bytes;
        else if (!closed) WriteAtomically(Path.Combine(folder, "lists", name + ".txt"), bytes);
    }

    private static void WriteAtomically(string path, byte[] bytes) {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        string pending = path + ".pending";
        File.WriteAllBytes(pending, bytes);
        File.Move(pending, path, overwrite: true);
    }

    /// Writes every copy's state, and the rules in force, unless the library
    /// closed. The caller holds the lock.
    private void SaveState() {
        if (folder is null || closed) return;
        var lists = new JsonObject();
        foreach (var (name, copy) in copies)
            lists[name] = copy.Encoded();
        try {
            WriteAtomically(Path.Combine(folder, "state.json"), Encoding.UTF8.GetBytes(new JsonObject { ["lists"] = lists }.ToJsonString()));
            if (publishedKey is not null)
                WriteAtomically(Path.Combine(folder, "rules", publishedKey + ".count"),
                    Encoding.UTF8.GetBytes(published.Identifiers.Count.ToString(System.Globalization.CultureInfo.InvariantCulture)));
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            // The copies stay in memory; the next save writes them.
        }
    }

    /// Reads what a previous launch kept. A copy whose text is gone starts the
    /// list over, as does a state that does not read, except for a list the
    /// person added whose text is still there.
    private void RestoreState() {
        if (folder is null) return;
        foreach (var (name, value) in KeptState()) {
            bool known = FilterList.Named(name) is not null || name == ResourcesName || name == LinkTrackingName || IsAdded(name);
            if (!known || value is not JsonObject state) continue;
            try {
                if (Copy.DigestIn(state) is not null && !File.Exists(Path.Combine(folder, "lists", name + ".txt"))) continue;
                copies[name] = Copy.Decoded(state, UsualRefresh);
            } catch (Exception error) when (error is InvalidOperationException or FormatException or ArgumentException) {
                // One copy's state that does not read costs only that copy.
            }
        }
        RecoverAddedLists();
    }

    /// The state the last save wrote, by the copies' names, or none when it
    /// does not read.
    private JsonObject KeptState() {
        try {
            return (JsonNode.Parse(File.ReadAllText(Path.Combine(folder!, "state.json"))) as JsonObject)?["lists"] as JsonObject ?? [];
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) {
            return [];
        }
    }

    /// Whether `name` is of a list the person added.
    private static bool IsAdded(string name) => name.StartsWith(AddedPrefix, StringComparison.Ordinal);

    /// An edit can replace the file before its digest is saved. Verify added
    /// lists before either cache is keyed: a cache hit skips reading the text.
    private void RecoverAddedLists() {
        try {
            var lists = new DirectoryInfo(Path.Combine(folder!, "lists"));
            if (!lists.Exists) return;
            foreach (var file in lists.EnumerateFiles(AddedPrefix + "*.txt")) {
                try {
                    if (file.Length > MaximumListBytes) continue;
                    string name = Path.GetFileNameWithoutExtension(file.Name);
                    if (copies.GetValueOrDefault(name)?.Digest is { } digest) {
                        using var stream = file.OpenRead();
                        if (Convert.ToHexStringLower(SHA256.HashData(stream)) == digest) continue;
                    }
                    TakeBack(name, File.ReadAllBytes(file.FullName));
                } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
                    // An unreadable list leaves the others recoverable.
                }
            }
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            // The next launch tries again.
        }
    }

    /// Keeps `bytes`, the text the device holds of the list `name` the person
    /// added, as its copy: its text may be nowhere else. One with an address is
    /// due, without validators, so what its server has replaces it. Answers
    /// whether `bytes` could be a list. The caller holds the lock, or is the
    /// constructor.
    private bool TakeBack(string name, byte[] bytes) {
        var text = new FilterListText(Encoding.UTF8.GetString(bytes));
        if (!IsList(text.Text) || text.RuleCount() == 0) return false;
        var held = copies.GetValueOrDefault(name);
        copies[name] = new(Digest(bytes), null, null, held?.UpdatedAt ?? clock.Now, clock.Now, held?.Refresh ?? UsualRefresh, 0,
            text.Title() ?? held?.Title);
        return true;
    }

    #endregion
}
