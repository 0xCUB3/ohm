import WebKit

/// Runs the content filter's scriptlets in a WebKit page's own world, before
/// the page's scripts: a main-frame navigation installs, as one user script,
/// what the core answers for the site it goes to, in place of the previous
/// site's. Only a page that owns its user content controller runs them; a
/// popup shares its opener's.
@MainActor
final class BrowserPageScriptletSession {
    // MARK: - Variables

    /// The scriptlets for a URL, or an empty script for none.
    private let scriptlets: @MainActor (URL) -> String
    private var installed: WKUserScript?

    // MARK: - Initializers

    init(scriptlets: @escaping @MainActor (URL) -> String) {
        self.scriptlets = scriptlets
    }

    /// The scriptlets of a page of `spaceID`, as `core` answers them.
    convenience init(core: OhmKernel, spaceID: UUID) {
        self.init { url in
            guard url.webScheme != nil else { return "" }
            return (try? core.query(PageScriptlets(spaceID: spaceID, url: url.absoluteString))) ?? ""
        }
    }

    // MARK: - Actions - Navigation

    /// Gives a main-frame navigation to `url` the scriptlets of its site before
    /// the page loads it. The script already installed stays when the site's
    /// scriptlets are the same, as between two pages of one site.
    func navigating(to url: URL, in controller: WKUserContentController) {
        let source = scriptlets(url)
        let wanted = source.isEmpty ? nil : source
        // A script the controller no longer holds, as after something removed
        // its user scripts, is no longer installed.
        if let current = installed, !controller.userScripts.contains(where: { $0 === current }) { installed = nil }
        // Compared byte for byte, as JavaScript compares source: Swift's own
        // equality holds a composed and a decomposed accent the same.
        guard !(installed?.source ?? "").utf8.elementsEqual(source.utf8) else { return }
        if let current = installed {
            // WebKit removes user scripts only all at once, so the others go back.
            let others = controller.userScripts.filter { $0 !== current }
            controller.removeAllUserScripts()
            others.forEach(controller.addUserScript)
        }
        installed = wanted.map {
            WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
        }
        if let installed { controller.addUserScript(installed) }
    }
}
