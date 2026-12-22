#if OHM_CHROMIUM_HOST
    import CryptoKit
    import Foundation
    import Observation

    /// Where Chromium's framework is. An app that carries it has nothing to do
    /// here. One that doesn't names the archive it was packaged with, which
    /// this fetches the first time a page needs Chromium and keeps in
    /// Application Support, apart from the app.
    @Observable @MainActor
    final class ChromiumEngineStore {
        // MARK: - Types

        enum State: Equatable {
            case missing
            /// How much has arrived, from 0 to 1.
            case fetching(Double)
            case unpacking
            case failed(String)
            case ready
        }

        /// What the packaging script wrote about the engine it left out.
        nonisolated struct Package: Decodable, Sendable {
            /// The engine's folder, named after the archive's checksum.
            let id: String
            let version: String
            /// The framework's binary inside the folder.
            let framework: String
            let sha256: String
            let size: Int64
            let url: URL?
        }

        private struct Failure: LocalizedError {
            let errorDescription: String?
        }

        // MARK: - Static Variables

        /// An engine no page used for this long goes, and comes back when one does.
        private static let unusedLimit: TimeInterval = 30 * 24 * 60 * 60

        // MARK: - Variables

        private(set) var state: State
        /// Nil when the app carries the engine itself.
        let package: Package?
        private let root: URL
        @ObservationIgnored private var fetch: Task<Void, Never>?

        /// The framework to load, or nil for the one inside the app.
        var framework: URL? { package.map { folder(of: $0).appendingPathComponent($0.framework) } }

        // MARK: - Initializers

        init(
            package: Package? = ChromiumEngineStore.packaged,
            root: URL = .applicationSupportDirectory.appending(path: "Ohm/Engines")
        ) {
            self.package = package
            self.root = root
            state = .missing
            guard let framework else {
                state = .ready
                return
            }
            if FileManager.default.fileExists(atPath: framework.path) { state = .ready }
            removeIfUnused()
        }

        private static var packaged: Package? {
            Bundle.main.url(forResource: "Ohm-Chromium-Engine", withExtension: "json")
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode(Package.self, from: $0) }
        }

        // MARK: - Actions

        /// Calls `ready` once the engine is on this Mac. A failure stays in
        /// `state` until the person tries again, whatever else asks for it.
        func prepare(retrying: Bool = false, _ ready: @escaping @MainActor () -> Void) {
            if case .failed = state, !retrying { return }
            guard let package, state != .ready else {
                markUsed()
                return ready()
            }
            guard fetch == nil else { return }
            state = .fetching(0)
            fetch = Task {
                do {
                    try await install(package)
                    state = .ready
                    markUsed()
                    ready()
                } catch where Task.isCancelled {
                    state = .missing
                } catch {
                    DiagnosticLog.pages.error("Chromium didn't arrive: \(DiagnosticLog.describe(error))")
                    state = .failed(error.localizedDescription)
                }
                fetch = nil
            }
        }

        /// Stops the download. The next page that needs Chromium begins it again.
        func cancel() { fetch?.cancel() }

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
            removeOthers(than: package)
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

        private func markUsed() {
            guard let package else { return }
            try? FileManager.default.setAttributes(
                [.modificationDate: Date.now], ofItemAtPath: folder(of: package).path)
        }

        /// Gives back the space of an engine that can be fetched again.
        private func removeIfUnused() {
            guard state == .ready, let package, package.url != nil else { return }
            let folder = folder(of: package)
            guard let used = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                Date.now.timeIntervalSince(used) > Self.unusedLimit,
                (try? FileManager.default.removeItem(at: folder)) != nil
            else { return }
            state = .missing
        }

        /// The engines earlier versions of the app used.
        private func removeOthers(than package: Package) {
            let folders =
                (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            // An engine's folder is named after its checksum. Whatever else is here isn't ours to remove.
            for folder in folders
            where folder.lastPathComponent != package.id
                && folder.lastPathComponent.wholeMatch(of: /[0-9a-f]{20}/) != nil
            {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
#endif
