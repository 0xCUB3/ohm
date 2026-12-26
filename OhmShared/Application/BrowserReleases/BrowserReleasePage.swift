import Foundation

struct BrowserAboutBuildInformation: Equatable, Sendable {
    let version: String
    let build: String
    let bundleIdentifier: String
    /// The short hash of the commit the build was made from, or nil when the build doesn't name one.
    let commit: String?

    static let current = BrowserAboutBuildInformation(bundle: .main)

    init(bundle: Bundle) {
        let info = bundle.infoDictionary ?? [:]
        version = info["CFBundleShortVersionString"] as? String ?? "—"
        build = info["CFBundleVersion"] as? String ?? "—"
        bundleIdentifier = bundle.bundleIdentifier ?? ProductIdentity.bundleIdentifier
        let commit = (info["OhmGitCommit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.commit = commit?.wholeMatch(of: /[0-9a-f]{7,40}/) == nil ? nil : commit
    }
}

/// A release's page on Ohm's site, which lists everything that changed in
/// it, at `/releases/<platform>/<channel>/<version>/`. The site sends the
/// address of a version without a page of its own to the release that holds
/// it, so every version Ohm names opens a page.
struct BrowserReleasePage: Equatable, Sendable {
    // MARK: - Types

    /// A release line the site lists, under the platform that ships it.
    struct Channel: Hashable, Sendable {
        static let stable = Channel(platform: "mac", name: "stable")
        static let nightly = Channel(platform: "mac", name: "nightly")
        static let development = Channel(platform: "mac", name: "development")

        /// The platform's name in the site's addresses.
        let platform: String
        /// The channel's name in the site's addresses.
        let name: String
    }

    // MARK: - Variables

    let version: String
    let channel: Channel

    // MARK: - Actions - Launch

    /// Tells the core which release this launch runs, which it keeps as the
    /// one this device launched last. A showcase launch tells it nothing, so
    /// its windows open as seeded.
    @MainActor static func noteLaunch(in core: OhmKernel, environment: BrowserLaunchEnvironment) {
        guard !environment.presentsShowcaseSession else { return }
        _ = try? core.send(NoteLaunchRelease(version: BrowserAboutBuildInformation.current.version))
    }
}
