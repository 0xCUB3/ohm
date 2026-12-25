import Foundation
import UIKit

/// iOS and iPadOS presentation of extension prompts, alerts and opened tabs.
extension BrowserExtensions {
    // MARK: - Actions - Prompts

    /// Asks the person whether to add the extension an engine verified.
    func ask(_ asked: ExtensionInstallAsked) {
        let question = asked.question
        let title = String(localized: "Add “\(question.name.isEmpty ? question.extensionID : question.name)”?")
        let message =
            question.permissions.isEmpty
            ? String(localized: "It doesn’t ask for any special access.")
            : String(localized: "It can:") + "\n" + question.permissions.map { "• \($0)" }.joined(separator: "\n")

        var choices: [MobileBrowserDialogPresenter.Choice<(accepted: Bool, withholds: Bool)>] = []
        if question.canWithholdSiteAccess {
            choices.append(
                .init(title: String(localized: "Add Extension")) { _ in (accepted: true, withholds: false) })
            choices.append(
                .init(title: String(localized: "Only on Websites I Allow")) { _ in (accepted: true, withholds: true) })
        } else {
            choices.append(
                .init(title: String(localized: "Add Extension")) { _ in (accepted: true, withholds: false) })
        }
        choices.append(.init(title: String(localized: "Cancel"), style: .cancel) { _ in (false, false) })

        MobileBrowserDialogPresenter.ask(title, message: message, choices: choices, otherwise: (false, false)) {
            [weak self] result in
            self?.send(
                AnswerExtensionInstall(
                    promptID: asked.promptID, accepted: result.accepted,
                    withholdsSiteAccess: result.withholds && question.canWithholdSiteAccess, copySpaceIDs: []))
        }
    }

    /// Asks the person about access an extension wants beyond what it had.
    func allowsMoreAccess(name: String, access: [String]) async -> Bool {
        await MobileBrowserDialogPresenter.ask(
            String(localized: "“\(name)” wants more access"),
            message: access.map { "• \($0)" }.joined(separator: "\n"),
            choices: [
                .init(title: String(localized: "Allow")) { _ in true },
                .init(title: String(localized: "Don’t Allow"), style: .cancel) { _ in false },
            ], otherwise: false)
    }

    /// Confirms removing the extension from `space`.
    func confirmRemoval(_ item: InstalledExtension, in space: SpaceModel) {
        MobileBrowserDialogPresenter.ask(
            String(localized: "Remove “\(item.name)”?"),
            message: String(localized: "Its settings and data are removed too."),
            choices: [
                .init(title: String(localized: "Remove"), style: .destructive) { _ in true },
                .init(title: String(localized: "Cancel"), style: .cancel) { _ in false },
            ], otherwise: false
        ) { [weak self] accepted in
            if accepted { self?.change(item, .remove, in: space) }
        }
    }

    // MARK: - Actions - Notices

    /// Tells the person on iPhone where a newly installed extension lives, since
    /// iPhone has no customizable toolbar.
    func announceInstall(_ extensionID: String, in spaceID: UUID) async {
        guard let pool = windows().first,
            UIDevice.current.userInterfaceIdiom == .phone
                || pool.presentationWindow?.traitCollection.horizontalSizeClass != .regular,
            let space = pool.browser.spaceModel(spaceID)
        else { return }
        // `ExtensionInstalled` arrives just before `ExtensionsListed`, so wait briefly for the name.
        var name = installed(in: space).first { $0.id == extensionID }?.name
        var attempts = 0
        while name == nil && attempts < 10 {
            attempts += 1
            try? await Task.sleep(for: .milliseconds(100))
            name = installed(in: space).first { $0.id == extensionID }?.name
        }
        guard let name, !name.isEmpty else { return }
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "“\(name)” is in the page menu"),
                systemImage: "puzzlepiece.extension"))
    }

    // MARK: - Actions - Navigation

    func openInBrowser(_ url: URL) {
        guard let pool = windows().first, pool.browser.openNewTab(url: url) != nil else { return }
        pool.select()
    }
}
