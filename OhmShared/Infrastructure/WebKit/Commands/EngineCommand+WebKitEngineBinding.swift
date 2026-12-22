import Foundation

extension EngineCommand {
    /// Runs the command on the WebKit binding, as the command's own
    /// `perform(on:)` says.
    @MainActor func perform(on binding: WebKitEngineBinding) {
        switch self {
        case .adoptOfferedPage(let command): command.perform(on: binding)
        case .approveEngineDownload(let command): command.perform(on: binding)
        case .cancelEngineDownload(let command): command.perform(on: binding)
        case .changeEngineExtension(let command): binding.extensions?.change(command)
        case .checkBeforeUnload(let command): command.perform(on: binding)
        case .closePage(let command): command.perform(on: binding)
        case .createPage(let command): command.perform(on: binding)
        case .downloadExtension(let command): binding.extensions?.download(command)
        case .dropStagedLink(let command): command.perform(on: binding)
        case .endExtensionInstall(let command): binding.extensions?.endInstall(command)
        case .eraseBrowsingData(let command): command.perform(on: binding)
        case .eraseProfileData(let command): command.perform(on: binding)
        case .eraseSiteData(let command): command.perform(on: binding)
        case .exitPictureInPicture(let command): command.perform(on: binding)
        case .goToHistoryEntry(let command): command.perform(on: binding)
        case .groupPages:
            // WebKit reports no tab groups, so the core never asks it for one.
            break
        case .installExtensionPackage(let command): binding.extensions?.install(command)
        case .listEngineExtensions(let command): binding.extensions?.list(command)
        case .loadPage(let command): command.perform(on: binding)
        // The toolbar shows the core's order.
        case .moveEngineExtensionPin: break
        case .pauseEngineDownload, .resumeEngineDownload:
            // WebKit downloads do not advertise these controls.
            break
        case .readSiteCookies(let command): command.perform(on: binding)
        case .readSiteData(let command): command.perform(on: binding)
        case .recoverPage(let command): command.perform(on: binding)
        case .rejectOfferedPage(let command): command.perform(on: binding)
        case .removeEngineDownload(let command): command.perform(on: binding)
        case .setEngineExtensionSites(let command): binding.extensions?.setSites(command)
        case .settleAuthentication(let command): command.perform(on: binding)
        case .settleDownloadDestination(let command): command.perform(on: binding)
        case .settleExtensionInstall(let command): binding.extensions?.settle(command)
        case .settlePermission(let command): command.perform(on: binding)
        case .settleScriptDialog(let command): command.perform(on: binding)
        case .stageNavigation(let command): command.perform(on: binding)
        case .writeSiteCookies(let command): command.perform(on: binding)
        }
    }
}
