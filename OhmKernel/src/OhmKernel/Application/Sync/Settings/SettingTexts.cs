using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The rules the person wrote or added as text, cut into pieces that travel on
/// their own, so changing a line sends the piece it is in. A piece is named by
/// what it holds, so two devices never hold different ones by one name, and is
/// cut where its own lines say, so the pieces around a change stay as they were.
/// They are files in `folder`, or in memory without one. Not thread-safe:
/// `SettingsSync` guards it.
internal sealed class SettingTexts(string? folder) {
    #region Static Variables

    /// The least and the most a piece holds. A record takes a megabyte in
    /// iCloud, and a message between linked devices four.
    private const int MinimumBytes = 16 * 1024;
    private const int MaximumBytes = 128 * 1024;
    /// One line in this many ends a piece that holds enough.
    private const uint LinesToACut = 512;

    #endregion

    #region Variables

    private readonly Dictionary<Guid, byte[]> held = [];

    #endregion

    #region Actions - Texts

    /// Keeps `text`, and answers its pieces.
    public JsonArray Keep(string text) {
        var bytes = Encoding.UTF8.GetBytes(text);
        var pieces = new JsonArray();
        for (int start = 0; start < bytes.Length;) {
            int end = End(bytes, start);
            pieces.Add((JsonNode)Keep(bytes[start..end]).ToString("D"));
            start = end;
        }
        return pieces;
    }

    /// The text `pieces` make, or null while one is missing.
    public string? Read(JsonArray pieces) {
        var bytes = new List<byte>();
        foreach (var piece in pieces) {
            if (Read(Guid.Parse(piece!.GetValue<string>())) is not { } part) return null;
            bytes.AddRange(part);
        }
        return Encoding.UTF8.GetString([.. bytes]);
    }

    /// The pieces of the lines of both texts: the first as it is, then each
    /// line only the second has, in its order. The first alone where both
    /// would be longer than `maximumBytes`.
    public JsonArray Unite(JsonArray first, JsonArray second, int maximumBytes) {
        if (Read(first) is not { } text || Read(second) is not { } other) return first;
        var lines = text.Split('\n').ToHashSet();
        var added = other.Split('\n').Where(lines.Add).ToArray();
        if (added.Length == 0) return first;
        string joined = (text.Length == 0 || text.EndsWith('\n') ? text : text + "\n") + string.Join('\n', added);
        return Encoding.UTF8.GetByteCount(joined) > maximumBytes ? first : Keep(joined);
    }

    private static int End(byte[] bytes, int start) {
        int line = start;
        while (true) {
            int feed = Array.IndexOf(bytes, (byte)'\n', line);
            int next = feed < 0 ? bytes.Length : feed + 1;
            if (next - start > MaximumBytes) return line > start ? line : start + MaximumBytes;
            uint hash = 2_166_136_261;
            foreach (byte value in bytes.AsSpan(line, next - line)) hash = unchecked((hash ^ value) * 16_777_619);
            if (next == bytes.Length || (next - start >= MinimumBytes && hash % LinesToACut == 0)) return next;
            line = next;
        }
    }

    #endregion

    #region Actions - Pieces

    /// How a piece that holds `bytes` is named.
    public static Guid NameOf(byte[] bytes) => new(SHA256.HashData(bytes).AsSpan(0, 16));

    /// Keeps a piece, and answers its name.
    public Guid Keep(byte[] bytes) {
        var name = NameOf(bytes);
        if (Holds(name)) return name;
        if (folder is null) {
            held[name] = bytes;
            return name;
        }
        Directory.CreateDirectory(folder);
        string pending = PathOf(name) + ".pending";
        File.WriteAllBytes(pending, bytes);
        File.Move(pending, PathOf(name), overwrite: true);
        return name;
    }

    public bool Holds(Guid name) => folder is null ? held.ContainsKey(name) : File.Exists(PathOf(name));

    public byte[]? Read(Guid name) {
        if (folder is null) return held.GetValueOrDefault(name);
        try {
            return File.ReadAllBytes(PathOf(name));
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return null;
        }
    }

    public void Forget(Guid name) {
        held.Remove(name);
        if (folder is not null) File.Delete(PathOf(name));
    }

    private string PathOf(Guid name) => Path.Combine(folder!, name.ToString("N"));

    #endregion
}
