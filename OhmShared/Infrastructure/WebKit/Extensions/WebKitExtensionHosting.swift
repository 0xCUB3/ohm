import WebKit

/// Runs web extensions in WebKit's pages for the binding, where the platform
/// has them. The core decides which Spaces may change and asks the person;
/// the host downloads, verifies, keeps and runs what they chose.
@MainActor
protocol WebKitExtensionHosting: AnyObject {
    // MARK: - Actions - Commands

    func list(_ command: ListEngineExtensions)
    func change(_ command: ChangeEngineExtension)
    func movePin(_ command: MoveEngineExtensionPin)
    func download(_ command: DownloadExtension)
    func install(_ command: InstallExtensionPackage)
    func settle(_ command: SettleExtensionInstall)
    func endInstall(_ command: EndExtensionInstall)
    /// Forgets every extension of a profile the core erases.
    func erase(_ profileID: UUID)

    // MARK: - Actions - Prompts

    func ask(_ asked: ExtensionInstallAsked)

    // MARK: - Actions - Pages

    /// Lets the profile's extensions run in pages built from `configuration`,
    /// which keep their website data in `store`.
    func prepare(_ configuration: WKWebViewConfiguration, for profileID: UUID, store: WKWebsiteDataStore)
    func opened(_ page: WebKitEnginePage)
    func closed(_ pageID: UUID)
}
