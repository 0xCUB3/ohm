import Darwin
import Foundation

/// Writes executable mock agent scripts for runtime tests without repeating shebang, directory, and `chmod` setup.
enum MockAgentScript {
    static func tempDirectory(prefix: String = "ohm-mock-agent") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    static func writePython(
        _ name: String,
        in directory: URL,
        imports: String = "json, sys",
        body: String
    ) throws -> URL {
        let header = imports.isEmpty ? "#!/usr/bin/env python3\n" : "#!/usr/bin/env python3\nimport \(imports)\n"
        return try writeExecutable(name, in: directory, contents: header + body + "\n")
    }

    @discardableResult
    static func writeExecutable(_ name: String, in directory: URL, contents: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return url
    }

    static func readJSONLines<T>(at url: URL, as _: T.Type = T.self) -> [T] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? T
        }
    }
}
