namespace OhmKernel.Contracts;

/// What a downloaded file is, by its extension, and the SF Symbol that stands
/// for it. `All` is append-only, since a kind travels as its index.
public sealed class DownloadFileKind {
    #region Static Variables

    public static readonly DownloadFileKind Image = new(name: "image", symbol: "photo.fill",
        extensions: ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff", "svg"]);
    public static readonly DownloadFileKind Pdf = new(name: "pdf", symbol: "doc.richtext.fill", extensions: ["pdf"]);
    public static readonly DownloadFileKind Archive = new(name: "archive", symbol: "archivebox.fill",
        extensions: ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar"]);
    public static readonly DownloadFileKind Audio = new(name: "audio", symbol: "waveform",
        extensions: ["mp3", "m4a", "aac", "wav", "aiff", "flac", "ogg"]);
    public static readonly DownloadFileKind Video = new(name: "video", symbol: "film.fill",
        extensions: ["mov", "mp4", "m4v", "avi", "mkv", "webm"]);
    public static readonly DownloadFileKind Text = new(name: "text", symbol: "doc.text.fill",
        extensions: ["txt", "md", "rtf", "doc", "docx", "pages", "csv"]);
    public static readonly DownloadFileKind DiskImage = new(name: "diskImage", symbol: "externaldrive.fill",
        extensions: ["dmg", "iso", "pkg"]);

    /// Any file no other kind names.
    public static readonly DownloadFileKind Document = new(name: "document", symbol: "doc.fill", extensions: []);

    public static IReadOnlyList<DownloadFileKind> All { get; } =
        [Image, Pdf, Archive, Audio, Video, Text, DiskImage, Document];

    #endregion

    #region Variables

    private readonly HashSet<string> extensionSet;

    public string Name { get; }

    /// The SF Symbol for a file of this kind.
    public string Symbol { get; }

    /// The lowercase file extensions of this kind, without leading dots.
    public IReadOnlyList<string> Extensions { get; }

    #endregion

    #region Constructors

    private DownloadFileKind(string name, string symbol, IReadOnlyList<string> extensions) {
        Name = name;
        Symbol = symbol;
        Extensions = extensions;
        extensionSet = new HashSet<string>(extensions, StringComparer.OrdinalIgnoreCase);
    }

    #endregion

    #region Actions - Lookup

    public static DownloadFileKind? Named(string? name) => All.FirstOrDefault(kind => kind.Name == name);

    /// The kind of the file named `filename`, by its path extension.
    public static DownloadFileKind ForFilename(string? filename) {
        string extension = PathExtension(filename);
        return extension.Length == 0 ? Document : All.FirstOrDefault(kind => kind.Matches(extension)) ?? Document;
    }

    /// Whether this kind owns `extension` (without its leading dot).
    public bool Matches(string extension) => extensionSet.Contains(extension);

    private static string PathExtension(string? filename) {
        if (string.IsNullOrEmpty(filename)) return "";
        int separator = filename.LastIndexOfAny(['/', '\\']);
        int nameStart = separator + 1;
        int dot = filename.LastIndexOf('.');
        if (dot <= nameStart || dot == filename.Length - 1) return "";
        return filename[(dot + 1)..];
    }

    #endregion
}
