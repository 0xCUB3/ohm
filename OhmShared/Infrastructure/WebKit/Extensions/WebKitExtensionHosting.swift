import WebKit

/// Runs web extensions in WebKit's pages for the binding, where the platform
/// has them. The core keeps the list each profile has and asks the person; the
/// host downloads, verifies, keeps and runs what they chose.
@MainActor
protocol WebKitExtensionHosting: AnyObject {
    // MARK: - Actions - Commands

    func list(_ command: ListEngineExtensions)
    func change(_ command: ChangeEngineExtension)
    func setSites(_ command: SetEngineExtensionSites)
    func download(_ command: DownloadExtension)
    func install(_ command: InstallExtensionPackage)
    func settle(_ command: SettleExtensionInstall)
    func endInstall(_ command: EndExtensionInstall)
    /// Forgets every extension of a profile the core erases.
    func erase(_ profileID: UUID)

    // MARK: - Actions - Pages

    /// Lets the profile's extensions run in pages built from `configuration`,
    /// which keep their website data in `store`.
    func prepare(_ configuration: WKWebViewConfiguration, for profileID: UUID, store: WKWebsiteDataStore)
    func prepareStorefront(for url: URL?, on page: WebKitEnginePage)
    func opened(_ page: WebKitEnginePage)
    func closed(_ pageID: UUID)
}
