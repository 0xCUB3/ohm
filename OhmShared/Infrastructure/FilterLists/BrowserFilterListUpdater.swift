import Foundation
import Network

/// Downloads the filter lists the core says are due, the catalog's and the ones
/// the person added, and hands each one back to the core, which keeps it,
/// converts it and decides when it is due again. The
/// updater only fetches, with the validators the core gives, so a list that has
/// not changed costs a conditional request. It first asks a minute after the
/// app starts, so a launch opens no connection and converts no list while the
/// first window settles, then every hour while it runs, and whenever the lists
/// change, so a list the person adds or turns on arrives at once. While the
/// device lacks a list it subscribes to, as on its first launch, it waits for
/// the first page or the launch delay instead of opening connections while the
/// app sits idle, then asks every minute until they arrive: nothing blocks what
/// only that list names. It asks for nothing while the device is offline, so no
/// download fails for that, and asks as soon as it is back. It
/// sends no cookies or stored credentials, follows redirects to https addresses
/// alone, puts a list's included parts in their places, and stops a download that
/// grows past what the core keeps.
@MainActor
final class BrowserFilterListUpdater {
    // MARK: - Types

    /// Follows a redirect only to another https address, so no one on the
    /// network can change a list on its way.
    private final class SecureRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(request.url?.webScheme?.isSecure == true ? request : nil)
        }
    }

    // MARK: - Static Variables

    private static let interval: Duration = .seconds(60 * 60)
    /// How often it asks while a list is missing, matching the core's first missing retry.
    private static let missingInterval: Duration = .seconds(60)
    /// How long after launch the first check waits.
    private static let launchDelay: Duration = .seconds(60)
    /// How long a list's server may go silent before the update gives up. The
    /// lists convert once every download reports, so one silent server holds
    /// the others back this long.
    private static let requestTimeout: TimeInterval = 15
    /// What starts a line that stands for another file of the list.
    nonisolated private static let include = "!#include "
    /// How deep a list's parts may include parts of their own.
    nonisolated private static let maximumDepth = 5
    /// The most a list may hold, as the core keeps it.
    nonisolated private static let maximumBytes = CapacityLimits.current.filterListBytes

    // MARK: - Variables

    private let core: OhmKernel
    private let session: URLSession
    private var schedule: Task<Void, Never>?
    private var initialWait: Task<Void, Never>?
    private var hasStartedChecking = false
    private var isChecking = false
    /// Whether a check came in while one ran.
    private var checksAgain = false
    /// Backoff exponent for consecutive checks that still lack a subscribed list.
    private var missingAttempts = 0
    /// Continuation woken when connectivity returns while offline.
    private var onlineWaiter: CheckedContinuation<Void, Never>?
    private let network = NWPathMonitor()

    isolated deinit {
        onlineWaiter?.resume()
        onlineWaiter = nil
    }
    /// Whether the device reaches the network, as far as the system knows.
    private(set) var isOnline = true

    /// Whether the device lacks a list it subscribes to.
    private var lacksList: Bool {
        let lists = core.state.filterLists
        return lists.isOn && lists.lists.contains { $0.isOn && $0.updatedAt == nil }
    }

    // MARK: - Initializers

    init(core: OhmKernel) {
        self.core = core
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        session = URLSession(configuration: configuration)
    }

    // MARK: - Actions - Scheduling

    /// Checks a minute from now, or once the first page opens while a list is
    /// missing, then as often as that asks and whenever the lists or Super
    /// Copy change, until the updater goes away.
    func start() {
        guard schedule == nil else { return }
        network.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.isOnline != isOnline else { return }
                self.isOnline = isOnline
                if isOnline {
                    self.missingAttempts = 0
                    self.onlineWaiter?.resume()
                    self.onlineWaiter = nil
                    if self.hasStartedChecking { await self.check() }
                }
            }
        }
        network.start(queue: .main)
        schedule = Task { [weak self] in
            guard let lacksList = self?.lacksList else { return }
            if lacksList {
                if self?.core.state.pages.isEmpty == true {
                    let wait = Task<Void, Never> { _ = try? await Task.sleep(for: Self.launchDelay) }
                    self?.initialWait = wait
                    self?.watchForFirstPage()
                    await wait.value
                    self?.initialWait = nil
                }
            } else {
                try? await Task.sleep(for: Self.launchDelay)
            }
            guard !Task.isCancelled else { return }
            self?.hasStartedChecking = true
            self?.checkWhenListsChange()
            while !Task.isCancelled {
                guard let self else { return }
                if !self.isOnline {
                    await withCheckedContinuation { continuation in
                        if self.isOnline || Task.isCancelled {
                            continuation.resume()
                        } else {
                            self.onlineWaiter = continuation
                        }
                    }
                    continue
                }
                await self.check()
                let interval: Duration
                if self.lacksList {
                    let shift = min(self.missingAttempts, 6)
                    self.missingAttempts += 1
                    interval = min(Self.interval, Self.missingInterval * (1 << shift))
                } else {
                    self.missingAttempts = 0
                    interval = Self.interval
                }
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// Wakes the initial launch wait as soon as a page opens, so a first
    /// install downloads missing lists when browsing begins without opening
    /// connections during a cold idle launch.
    private func watchForFirstPage() {
        guard !hasStartedChecking else { return }
        withObservationTracking {
            if !core.state.pages.isEmpty { initialWait?.cancel() }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.hasStartedChecking else { return }
                if !self.core.state.pages.isEmpty {
                    self.initialWait?.cancel()
                } else {
                    self.watchForFirstPage()
                }
            }
        }
    }

    /// Checks again once the core's lists change, or Super Copy, which keeps
    /// a list of its own, watching again first so a change during the check
    /// is not missed. The core answers only what is due, so a change a
    /// download made asks for nothing more.
    private func checkWhenListsChange() {
        withObservationTracking {
            _ = core.state.filterLists
            _ = core.state.linkPreferences?.cleansCopiedLinks
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.schedule?.isCancelled == false else { return }
                self.checkWhenListsChange()
                await self.check()
            }
        }
    }

    /// Downloads the lists due now together, and asks again when a check came
    /// in meanwhile.
    func check() async {
        guard isOnline else { return }
        guard !isChecking else {
            checksAgain = true
            return
        }
        isChecking = true
        defer { isChecking = false }
        repeat {
            checksAgain = false
            await withTaskGroup { group in
                for fetch in (try? core.query(DueFilterDownloads())) ?? [] {
                    group.addTask { await self.download(fetch) }
                }
            }
        } while checksAgain
    }

    // MARK: - Actions - Downloading

    private func download(_ fetch: FilterDownload) async {
        _ = try? core.send(await Self.outcome(of: fetch, in: session))
    }

    /// What the download of `fetch` brought, as the intent that tells the
    /// core. The body goes to a temporary file off the main actor, and one
    /// past `maximumBytes` is given up.
    nonisolated private static func outcome(of fetch: FilterDownload, in session: URLSession) async -> any Intent {
        guard let url = URL(string: fetch.url) else { return FilterDownloadFailed(id: fetch.id) }
        var request = URLRequest(url: url)
        if let entityTag = fetch.entityTag { request.setValue(entityTag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified = fetch.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        do {
            let (file, response) = try await session.download(for: request, delegate: SecureRedirects())
            defer { try? FileManager.default.removeItem(at: file) }
            guard let response = response as? HTTPURLResponse else { return FilterDownloadFailed(id: fetch.id) }
            if response.statusCode == 304 { return FilterDownloadNotModified(id: fetch.id) }
            guard response.statusCode == 200 else { return FilterDownloadFailed(id: fetch.id) }
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard response.expectedContentLength <= maximumBytes, size <= maximumBytes else {
                return FilterDownloadTooLarge(id: fetch.id)
            }
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard let text = String(data: data, encoding: .utf8) else {
                return FilterDownloadFailed(id: fetch.id)
            }
            guard text.contains(include) else {
                return FilterDownloadFetched(
                    id: fetch.id, text: text,
                    entityTag: response.value(forHTTPHeaderField: "ETag"),
                    lastModified: response.value(forHTTPHeaderField: "Last-Modified"))
            }
            // What the server says of the list alone says nothing of its parts.
            let whole = await inlined(text, from: url, within: [url], in: session)
            guard whole.utf8.count <= maximumBytes else { return FilterDownloadTooLarge(id: fetch.id) }
            return FilterDownloadFetched(id: fetch.id, text: whole, entityTag: nil, lastModified: nil)
        } catch {
            return FilterDownloadFailed(id: fetch.id)
        }
    }

    /// The list `text` from `url` with each part an `!#include` line names in
    /// that line's place, from the list's own server alone. A part that does
    /// not arrive, or that includes itself through `parents`, is left out.
    nonisolated private static func inlined(
        _ text: String, from url: URL, within parents: Set<URL>, in session: URLSession
    ) async -> String {
        var lines: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard line.hasPrefix(include) else {
                lines.append(String(line))
                continue
            }
            let name = line.dropFirst(include.count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard parents.count <= maximumDepth, let part = URL(string: name, relativeTo: url)?.absoluteURL,
                part.scheme == url.scheme, part.host() == url.host(), part.port == url.port, !parents.contains(part),
                let (data, response) = try? await session.data(from: part, delegate: SecureRedirects()),
                (response as? HTTPURLResponse)?.statusCode == 200, data.count <= maximumBytes
            else { continue }
            lines.append(
                await inlined(
                    String(decoding: data, as: UTF8.self), from: part, within: parents.union([part]), in: session))
        }
        return lines.joined(separator: "\n")
    }
}
