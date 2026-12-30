import Darwin
import Foundation

/// Files only the person's own account can read, written whole or not at all.
public enum PrivateFile {
    /// Another account may have written the file, or something else stands in its place.
    public struct Untrusted: LocalizedError, Equatable {
        public let path: String
        public var errorDescription: String? {
            "Ohm didn’t open \(path), since it isn’t a plain file that only you can change."
        }
    }

    /// The file at `url`, or nil when there is none. Throws `Untrusted` for a link, for anything but a plain file, and
    /// for one that belongs to another account or that others can write.
    public static func read(_ url: URL) throws -> Data? {
        // Without `O_NONBLOCK` a pipe in its place would hold the caller up.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw Untrusted(path: url.path) }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        var status = stat()
        guard fstat(fd, &status) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard status.st_mode & S_IFMT == S_IFREG, status.st_uid == getuid(), status.st_mode & (S_IWGRP | S_IWOTH) == 0
        else { throw Untrusted(path: url.path) }
        return try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
    }

    /// Writes all of `data`, or answers false with `errno` saying why.
    public static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            var written = 0
            while written < buffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), buffer.count - written)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else {
                    if count == 0 { errno = EIO }
                    return false
                }
                written += count
            }
            return true
        }
    }

    /// Replaces the file at `url` through a temporary one beside it, so a crash leaves the old text or the new.
    public static func replace(_ url: URL, with data: Data) throws {
        func check(_ succeeded: Bool) throws {
            guard succeeded else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp").path
        let fd = open(temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        try check(fd >= 0)
        defer { unlink(temporary) }
        do {
            defer { close(fd) }
            try check(fchmod(fd, 0o600) == 0)
            try check(writeAll(data, to: fd))
            try check(fsync(fd) == 0)
        }
        try check(rename(temporary, url.path) == 0)
        let folderFD = open(folder.path, O_RDONLY | O_DIRECTORY)
        if folderFD >= 0 {
            _ = fsync(folderFD)
            close(folderFD)
        }
    }
}
