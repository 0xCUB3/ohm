import Darwin
import Foundation

/// Files only the person's own account can read, written whole or not at all.
public enum PrivateFile {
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
