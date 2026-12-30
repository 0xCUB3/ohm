using System.IO.Compression;

using OhmKernel.Contracts;

using static System.Buffers.Binary.BinaryPrimitives;

namespace OhmKernel.Application;

/// Safari's small, single-disk ZIP. ZipArchive builds its entire entry list
/// on first access, so bound the directory before asking for any entries.
internal static class SafariArchive {
    #region Static Variables

    private const int MaximumEntries = 256;
    private const int EndRecordSize = 22;
    private const int EntryHeaderSize = 46;

    #endregion

    #region Actions - Opening

    public static ZipArchive Open(Stream file) {
        ArgumentNullException.ThrowIfNull(file);
        if (file.Length > BookmarkFile.MaximumBytes) throw new Rejected(new BookmarksTooLarge());
        if (file.Length < EndRecordSize) throw new InvalidDataException();

        // Only the ZIP comment (at most 65,535 bytes) follows the end record.
        byte[] tail = new byte[Math.Min(file.Length, EndRecordSize + ushort.MaxValue)];
        file.Seek(-tail.Length, SeekOrigin.End);
        file.ReadExactly(tail);
        int offset = tail.AsSpan(0, tail.Length - EndRecordSize + 4).LastIndexOf("PK\x05\x06"u8);
        if (offset < 0) throw new InvalidDataException();
        var end = tail.AsSpan(offset);
        int count = ReadUInt16LittleEndian(end[10..]);
        if (count > MaximumEntries) throw new Rejected(new BookmarksTooLarge());
        long directory = ReadUInt32LittleEndian(end[16..]);
        long boundary = file.Length - end.Length;
        if (ReadUInt32LittleEndian(end[4..]) != 0 || ReadUInt16LittleEndian(end[8..]) != count
            || ReadUInt16LittleEndian(end[20..]) != end.Length - EndRecordSize
            || directory + ReadUInt32LittleEndian(end[12..]) != boundary) throw new InvalidDataException();

        // A forged low count must not let a much larger directory through.
        file.Position = directory;
        Span<byte> header = stackalloc byte[EntryHeaderSize];
        for (int index = 0; index < count; index++) {
            if (file.Position + EntryHeaderSize > boundary) throw new InvalidDataException();
            file.ReadExactly(header);
            if (!header.StartsWith("PK\x01\x02"u8)) throw new InvalidDataException();
            file.Position += ReadUInt16LittleEndian(header[28..]) + ReadUInt16LittleEndian(header[30..])
                + ReadUInt16LittleEndian(header[32..]);
        }
        if (file.Position != boundary) throw new InvalidDataException();
        file.Position = 0;
        return new ZipArchive(file, ZipArchiveMode.Read, leaveOpen: true);
    }

    #endregion
}
