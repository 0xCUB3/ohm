using System.IO.Compression;
using System.Text.Json;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// Safari localizes the names of its files. Read only bookmark HTML and
/// history JSON, across all profiles, without extracting anything to disk.
internal sealed class SafariExport(DateTimeOffset now) {
    #region Variables

    private readonly BookmarkDraft bookmarks = new();
    private readonly SafariHistory history = new();
    private readonly List<ImportLeftOut> leftOut = [];
    private int remaining = BookmarkFile.MaximumBytes;
    private bool recognized;

    #endregion

    #region Actions - Reading

    public static ImportedSpaces Read(string path, IIdSource ids, DateTimeOffset now) {
        var export = new SafariExport(now);
        if (path.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) {
            export.ReadArchive(path);
        } else {
            var contents = ImportFile.Read(path, BookmarkFile.MaximumBytes, new BookmarksTooLarge(), new FileUnreadable());
            NetscapeBookmarks.Read(contents, now, export.bookmarks);
        }
        return export.Spaces(ids);
    }

    private ImportedSpaces Spaces(IIdSource ids) {
        var source = ImportSource.Safari;
        var space = bookmarks.Space(source, ids, now, BookmarkDraft.MaximumBookmarks, FolderTree.MaximumCount, out bool cut, history.Entries)
            ?? throw new Rejected(new BookmarksHaveNoLinks());
        if (cut) leftOut.Add(new(source.Title, new BookmarksOverLimits()));
        if (history.IsCut) leftOut.Add(new(source.Title, new SessionOverLimits()));
        return new([space], [], leftOut);
    }

    private void ReadArchive(string path) {
        try {
            using var file = File.OpenRead(path);
            using var archive = SafariArchive.Open(file);
            foreach (var entry in archive.Entries) {
                if (entry.FullName.StartsWith("__MACOSX/", StringComparison.OrdinalIgnoreCase)
                    || entry.FullName.StartsWith("../", StringComparison.Ordinal)
                    || entry.FullName.IndexOf('/') != entry.FullName.LastIndexOf('/')) continue;
                ReadEntry(entry);
            }
            if (!recognized) throw new Rejected(leftOut.FirstOrDefault()?.Reason ?? new BookmarksUnrecognized());
        } catch (InvalidDataException) {
            throw new Rejected(new BookmarksUnrecognized());
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) {
            throw new Rejected(new FileUnreadable());
        }
    }

    private void ReadEntry(ZipArchiveEntry entry) {
        bool html = entry.Name.EndsWith(".html", StringComparison.OrdinalIgnoreCase);
        if (!html && !entry.Name.EndsWith(".json", StringComparison.OrdinalIgnoreCase)) return;
        if (entry.Length > remaining) throw new Rejected(new BookmarksTooLarge());
        try {
            using var input = entry.Open();
            if (html) {
                var contents = Contents(input, (int)entry.Length, []);
                bookmarks.BeginFile();
                NetscapeBookmarks.Read(contents, now, bookmarks);
            } else if (!ReadHistory(input, (int)entry.Length)) {
                return;
            }
            recognized = true;
        } catch (Rejected error) when (error.Rejection is BookmarksUnrecognized) {
            leftOut.Add(new(entry.Name, error.Rejection));
        } catch (Exception error) when (error is InvalidDataException or JsonException or InvalidOperationException) {
            leftOut.Add(new(entry.Name, new BookmarksUnrecognized()));
        } catch (Exception error) when (error is IOException or NotSupportedException) {
            leftOut.Add(new(entry.Name, new FileUnreadable()));
        }
    }

    private bool ReadHistory(Stream input, int length) {
        Span<byte> prefix = stackalloc byte[Math.Min(length, SafariHistory.HeaderBytes)];
        int size = 0;
        while (size < prefix.Length) {
            int next = Math.Min(prefix.Length, Math.Max(128, size * 2));
            remaining -= next - size;
            input.ReadExactly(prefix[size..next]);
            size = next;
            if (SafariHistory.Recognizes(prefix[..size]) is not { } matches) continue;
            if (!matches) return false;
            history.Read(Contents(input, length, prefix[..size]));
            return true;
        }
        throw new InvalidDataException();
    }

    /// Charge every byte once, including failed reads, and never inflate
    /// beyond the declared size even if the directory understates it.
    private byte[] Contents(Stream input, int length, ReadOnlySpan<byte> prefix) {
        remaining -= length - prefix.Length;
        var bytes = new byte[length];
        prefix.CopyTo(bytes);
        input.ReadExactly(bytes.AsSpan(prefix.Length));
        if (input.ReadByte() != -1) throw new Rejected(new BookmarksTooLarge());
        return bytes;
    }

    #endregion
}
