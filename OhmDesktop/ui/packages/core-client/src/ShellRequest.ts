/**
 * A named WebUI operation handled by `DesktopBridge::OnCall` in Ohm's
 * Chromium shell (`ohm_desktop_ui.cc`). Each member owns its wire spelling.
 */
export class ShellRequest {
    // #region Static Variables

    public static readonly hello = new ShellRequest("hello");
    public static readonly shortcuts = new ShellRequest("shortcuts");
    public static readonly create = new ShellRequest("create");
    public static readonly dispatch = new ShellRequest("dispatch");
    public static readonly handoffPage = new ShellRequest("handoffPage");
    public static readonly query = new ShellRequest("query");
    public static readonly registerEngine = new ShellRequest("registerEngine");
    public static readonly request = new ShellRequest("request");
    public static readonly installPageBridge = new ShellRequest("installPageBridge");
    public static readonly applyPageCosmetics = new ShellRequest("applyPageCosmetics");
    public static readonly pickPageElement = new ShellRequest("pickPageElement");
    public static readonly probeReaderMode = new ShellRequest("probeReaderMode");
    public static readonly showReaderMode = new ShellRequest("showReaderMode");
    public static readonly hideReaderMode = new ShellRequest("hideReaderMode");
    public static readonly answerLogin = new ShellRequest("answerLogin");
    public static readonly manageAddresses = new ShellRequest("manageAddresses");
    public static readonly managePaymentCards = new ShellRequest("managePaymentCards");
    public static readonly listPasswords = new ShellRequest("listPasswords");
    public static readonly managePasswords = new ShellRequest("managePasswords");
    public static readonly importPasswords = new ShellRequest("importPasswords");
    public static readonly exportPasswords = new ShellRequest("exportPasswords");
    public static readonly comparePasswordImport = new ShellRequest("comparePasswordImport");
    public static readonly commitPasswordImport = new ShellRequest("commitPasswordImport");
    public static readonly cancelPasswordImport = new ShellRequest("cancelPasswordImport");
    public static readonly embed = new ShellRequest("embed");
    public static readonly inspectorSurface = new ShellRequest("inspectorSurface");
    public static readonly configurePageSpelling = new ShellRequest("configurePageSpelling");
    public static readonly pageZoom = new ShellRequest("pageZoom");
    public static readonly window = new ShellRequest("window");
    public static readonly maximizeButtonBounds = new ShellRequest("maximizeButtonBounds");
    public static readonly taskbarProgress = new ShellRequest("taskbarProgress");
    public static readonly taskbarCommands = new ShellRequest("taskbarCommands");
    public static readonly downloadDestination = new ShellRequest("downloadDestination");
    public static readonly checkFilterLists = new ShellRequest("checkFilterLists");
    public static readonly fetchText = new ShellRequest("fetchText");
    public static readonly runExtension = new ShellRequest("runExtension");
    public static readonly sidePanelForPage = new ShellRequest("sidePanelForPage");
    public static readonly openSidePanel = new ShellRequest("openSidePanel");
    public static readonly closeSidePanel = new ShellRequest("closeSidePanel");
    public static readonly shownExtensionPopup = new ShellRequest("shownExtensionPopup");
    public static readonly closeExtensionPopup = new ShellRequest("closeExtensionPopup");
    public static readonly showWebToast = new ShellRequest("showWebToast");
    public static readonly closeWebToast = new ShellRequest("closeWebToast");
    public static readonly verifyOwner = new ShellRequest("verifyOwner");
    public static readonly copy = new ShellRequest("copy");
    public static readonly certificate = new ShellRequest("certificate");
    public static readonly share = new ShellRequest("share");
    public static readonly openDownload = new ShellRequest("openDownload");
    public static readonly showDownload = new ShellRequest("showDownload");
    public static readonly finishExternalApplication = new ShellRequest("finishExternalApplication");
    public static readonly launchOpens = new ShellRequest("launchOpens");
    public static readonly windowOpens = new ShellRequest("windowOpens");
    public static readonly defaultBrowser = new ShellRequest("defaultBrowser");
    public static readonly openDefaultApps = new ShellRequest("openDefaultApps");
    public static readonly updateSettings = new ShellRequest("updateSettings");
    public static readonly updateFeed = new ShellRequest("updateFeed");
    public static readonly installUpdate = new ShellRequest("installUpdate");
    public static readonly openFiles = new ShellRequest("openFiles");
    public static readonly openFile = new ShellRequest("openFile");
    public static readonly saveFile = new ShellRequest("saveFile");
    public static readonly chooseFolder = new ShellRequest("chooseFolder");
    public static readonly captureFailure = new ShellRequest("captureFailure");
    public static readonly readClipboardText = new ShellRequest("readClipboardText");
    public static readonly printPage = new ShellRequest("printPage");
    public static readonly editPage = new ShellRequest("editPage");
    public static readonly pageMenu = new ShellRequest("pageMenu");
    public static readonly placements = new ShellRequest("placements");
    public static readonly quit = new ShellRequest("quit");
    public static readonly updateReport = new ShellRequest("updateReport");
    public static readonly sessionRecovery = new ShellRequest("sessionRecovery");
    public static readonly restoreSession = new ShellRequest("restoreSession");
    public static readonly showSavedFiles = new ShellRequest("showSavedFiles");

    /** Every operation the interface can send to Ohm's Chromium shell. */
    public static readonly all: readonly ShellRequest[] = [
        ShellRequest.hello,
        ShellRequest.shortcuts,
        ShellRequest.create,
        ShellRequest.dispatch,
        ShellRequest.handoffPage,
        ShellRequest.query,
        ShellRequest.registerEngine,
        ShellRequest.request,
        ShellRequest.installPageBridge,
        ShellRequest.applyPageCosmetics,
        ShellRequest.pickPageElement,
        ShellRequest.probeReaderMode,
        ShellRequest.showReaderMode,
        ShellRequest.hideReaderMode,
        ShellRequest.answerLogin,
        ShellRequest.manageAddresses,
        ShellRequest.managePaymentCards,
        ShellRequest.listPasswords,
        ShellRequest.managePasswords,
        ShellRequest.importPasswords,
        ShellRequest.exportPasswords,
        ShellRequest.comparePasswordImport,
        ShellRequest.commitPasswordImport,
        ShellRequest.cancelPasswordImport,
        ShellRequest.embed,
        ShellRequest.inspectorSurface,
        ShellRequest.configurePageSpelling,
        ShellRequest.pageZoom,
        ShellRequest.window,
        ShellRequest.maximizeButtonBounds,
        ShellRequest.taskbarProgress,
        ShellRequest.taskbarCommands,
        ShellRequest.downloadDestination,
        ShellRequest.checkFilterLists,
        ShellRequest.fetchText,
        ShellRequest.runExtension,
        ShellRequest.sidePanelForPage,
        ShellRequest.openSidePanel,
        ShellRequest.closeSidePanel,
        ShellRequest.shownExtensionPopup,
        ShellRequest.closeExtensionPopup,
        ShellRequest.showWebToast,
        ShellRequest.closeWebToast,
        ShellRequest.verifyOwner,
        ShellRequest.copy,
        ShellRequest.certificate,
        ShellRequest.share,
        ShellRequest.openDownload,
        ShellRequest.showDownload,
        ShellRequest.finishExternalApplication,
        ShellRequest.launchOpens,
        ShellRequest.windowOpens,
        ShellRequest.defaultBrowser,
        ShellRequest.openDefaultApps,
        ShellRequest.updateSettings,
        ShellRequest.updateFeed,
        ShellRequest.installUpdate,
        ShellRequest.openFiles,
        ShellRequest.openFile,
        ShellRequest.saveFile,
        ShellRequest.chooseFolder,
        ShellRequest.captureFailure,
        ShellRequest.readClipboardText,
        ShellRequest.printPage,
        ShellRequest.editPage,
        ShellRequest.pageMenu,
        ShellRequest.placements,
        ShellRequest.quit,
        ShellRequest.updateReport,
        ShellRequest.sessionRecovery,
        ShellRequest.restoreSession,
        ShellRequest.showSavedFiles,
    ];

    // #endregion

    // #region Variables

    /** The operation name passed as the second element of the `ohmKernel` WebUI message. */
    public readonly name: string;

    // #endregion

    // #region Constructors

    private constructor(name: string) {
        this.name = name;
    }

    // #endregion
}
