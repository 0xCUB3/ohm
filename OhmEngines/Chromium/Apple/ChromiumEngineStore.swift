#if OHM_CHROMIUM_HOST
    import CryptoKit
    import Foundation
    import Observation

    /// Where Chromium's framework is. An app that carries it has nothing to do
    /// here. One that doesn't names the archive it was packaged with, which
    /// this downloads once the person says so and keeps in Application
    /// Support, apart from the app.
    @Observable @MainActor
    final class ChromiumEngineStore: EngineInstallation {
        // MARK: - Types

        /// What the packaging script wrote about the engine it left out.
        nonisolated struct Package: Decodable, Sendable {
            /// The engine's folder, named after the archive's checksum.
            let id: String
            let version: String
            /// The framework's binary inside the folder.
            let framework: String
            let sha256: String
            let size: Int64
            let sizeOnDisk: Int64
            let url: URL?
        }

        private struct Failure: LocalizedError {
            let errorDescription: String?
        }

        // MARK: - Variables

        private(set) var state = EngineInstallationState.missing
        /// Nil when the app carries the engine itself.
        let package: Package?
        var isRunning = false
        /// Called each time the engine has arrived.
        @ObservationIgnored var arrived: () -> Void = {}
        private let root: URL
        @ObservationIgnored private var fetch: Task<Void, Never>?

        var version: String { package?.version ?? "" }
        var size: Int64 { package?.size ?? 0 }
        var sizeOnDisk: Int64 { package?.sizeOnDisk ?? 0 }

        /// The framework to load, or nil for the one inside the app.
        var framework: URL? { package.map { folder(of: $0).appendingPathComponent($0.framework) } }

        // MARK: - Initializers

        init(
            package: Package? = ChromiumEngineStore.packaged,
            root: URL = .applicationSupportDirectory.appending(path: "Ohm/Engines")
        ) {
            self.package = package
            self.root = root
            guard let framework else {
                state = .ready
                return
            }
            if FileManager.default.fileExists(atPath: framework.path) { state = .ready }
        }

        private static var packaged: Package? {
            Bundle.main.url(forResource: "Ohm-Chromium-Engine", withExtension: "json")
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode(Package.self, from: $0) }
        }

        // MARK: - Actions

        /// Gets the engine a page waits for if the person already said yes:
        /// they had an earlier one, which an update of the app replaces.
        func update() {
            if state == .missing, !otherEngines.isEmpty { download() }
        }

        func download() {
            guard let package, state != .ready, fetch == nil else { return }
            state = .fetching(0)
            fetch = Task {
                do {
                    try await install(package)
                    state = .ready
                    arrived()
                } catch where Task.isCancelled {
                    state = .missing
                } catch {
                    DiagnosticLog.pages.error("Chromium didn't arrive: \(DiagnosticLog.describe(error))")
                    state = .failed(error.localizedDescription)
                }
                fetch = nil
            }
        }

        func cancel() { fetch?.cancel() }

        func remove() {
            guard let package, state == .ready, !isRunning else { return }
            for folder in otherEngines + [folder(of: package)] { try? FileManager.default.removeItem(at: folder) }
            state = .missing
        }

        private func install(_ package: Package) async throws {
            guard let url = package.url else {
                throw Failure(errorDescription: String(localized: "This copy of Ohm came without Chromium."))
            }
            let (bytes, response) = try await URLSession.shared.bytes(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Failure(errorDescription: String(localized: "It can't be downloaded right now. Try again later."))
            }
            let staging = root.appending(path: "incoming-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            let archive = try await Self.receive(bytes, of: package, in: staging) { [weak self] part in
                self?.state = .fetching(part)
            }
            try Task.checkCancellation()
            state = .unpacking
            try await Self.unpack(archive, in: staging)
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: archive)
            let folder = folder(of: package)
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.moveItem(at: staging, to: folder)
            for folder in otherEngines { try? FileManager.default.removeItem(at: folder) }
        }

        /// Writes the archive and checks it is the one the app was packaged with.
        @concurrent
        private nonisolated static func receive(
            _ bytes: URLSession.AsyncBytes, of package: Package, in folder: URL,
            progress: @escaping @MainActor (Double) -> Void
        ) async throws -> URL {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let archive = folder.appending(path: "engine.tar.xz")
            FileManager.default.createFile(atPath: archive.path, contents: nil)
            let file = try FileHandle(forWritingTo: archive)
            defer { try? file.close() }
            var hash = SHA256()
            var received: Int64 = 0
            var chunk = Data(capacity: 1 << 20)
            func flush() throws {
                hash.update(data: chunk)
                try file.write(contentsOf: chunk)
                received += Int64(chunk.count)
                chunk.removeAll(keepingCapacity: true)
            }
            for try await byte in bytes {
                chunk.append(byte)
                guard chunk.count == 1 << 20 else { continue }
                try flush()
                guard received <= package.size else { break }
                await progress(Double(received) / Double(package.size))
            }
            try flush()
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == package.sha256 else {
                throw Failure(errorDescription: String(localized: "The download was damaged."))
            }
            return archive
        }

        @concurrent
        private nonisolated static func unpack(_ archive: URL, in folder: URL) async throws {
            guard try run("/usr/bin/tar", "-xJf", archive.path, "-C", folder.path) else {
                throw Failure(errorDescription: String(localized: "There may not be enough space on this Mac."))
            }
            // What the browser saves is marked as downloaded, which macOS then
            // asks the person about. This is a part of the app, by its checksum.
            _ = try run("/usr/bin/xattr", "-dr", "com.apple.quarantine", folder.path)
        }

        private nonisolated static func run(_ tool: String, _ arguments: String...) throws -> Bool {
            let process = Process()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        }

        // MARK: - Actions - Folders

        private func folder(of package: Package) -> URL { root.appending(path: package.id) }

        /// The engines earlier versions of the app used. An engine's folder is
        /// named after its checksum; whatever else is here isn't ours.
        private var otherEngines: [URL] {
            let folders =
                (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            return folders.filter {
                $0.lastPathComponent != package?.id && $0.lastPathComponent.wholeMatch(of: /[0-9a-f]{20}/) != nil
            }
        }
    }
#endif
