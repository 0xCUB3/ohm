using static OhmKernel.Contracts.ShortcutModifiers;

namespace OhmKernel.Contracts;

public sealed partial class ShortcutCommand {
    #region Static Variables

    public static readonly ShortcutCommand ToggleReaderMode = new(Kinds.ToggleReaderMode, name: "toggleReaderMode",
        ShortcutSection.Page, title: "Show or Hide Reader", symbol: "doc.plaintext", searchTerms: "reader reading mode",
        menuTitle: "Show Reader",
        requiredCapability: EngineCapability.Reader, actsOnPage: true,
        availableWhen: (_, page) => page?.CanToggleReaderMode ?? true,
        pageToggle: (platform, page, _) => {
            if (!platform.Pages.RequiresReaderFacts) return null;
            var state = ReaderModeState.Of(page);
            return new(state.ActionTitle, state.Symbol, state.IsActive, page?.CanToggleReaderMode == true);
        },
        perform: run => {
            if (run.ShownPage is { HasDocument: true } page && page.Supports(EngineCapability.Reader)
                && run.PageAllows(facts => facts.CanToggleReaderMode,
                    defaultWhenAbsent: !run.App.Device.Platform.Pages.RequiresReaderFacts)) {
                run.Request(new ToggleReaderMode(page.Id));
            }
        });

    // The Mac shell owns the floating player, including a background tab's.
    public static readonly ShortcutCommand TogglePictureInPicture = new(Kinds.TogglePictureInPicture,
        name: "togglePictureInPicture", ShortcutSection.Page, title: "Enter or Hide Picture in Picture", symbol: "pip",
        shortcuts: [new(DevicePlatform.Desktop, Character("p", Command | Control), YieldsToOverrides: true)],
        searchTerms: "pip float video exit", menuTitle: "Enter Picture in Picture", actsOnPage: true,
        whenPageUsesKeys: ShortcutPreference.PreferOhm, supportedOn: platform => platform == DevicePlatform.Desktop,
        perform: _ => { });

    public static readonly ShortcutCommand ToggleContentBlocking = new(Kinds.ToggleContentBlocking,
        name: "toggleContentBlocking", ShortcutSection.Page, title: "Toggle Content Blocking", symbol: "shield",
        searchTerms: "ads trackers privacy protection", requiredCapability: EngineCapability.ContentBlocking,
        availableWhen: ShowingSpace, actsOnPage: true,
        perform: run => run.ShownPage?.ToggleContentBlocking(run));

    public static readonly ShortcutCommand BlockElement = new(Kinds.BlockElement, name: "blockElement",
        ShortcutSection.Page, title: "Hide Elements", symbol: "eye.slash",
        searchTerms: "block element zapper remove ads annoyance picker filter", requiredCapability: EngineCapability.ContentBlocking,
        supportedOn: platform => platform.SupportsElementBlocking,
        availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => {
            if (run.CommandPage is { ShowsSite: true } page && run.App.Device.BlocksContent
                && page.Supports(EngineCapability.ContentBlocking)) {
                run.Request(new StartElementBlocking(page.Id, FromContextMenu: false));
            }
        });

    public static readonly ShortcutCommand ShowBlockedElements = new(Kinds.ShowBlockedElements,
        name: "showBlockedElements", ShortcutSection.Page, title: "Show Hidden Elements", symbol: "eye",
        searchTerms: "unhide restore undo picker filter", requiredCapability: EngineCapability.ContentBlocking,
        availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => run.CommandPage?.ShowBlockedElements(run));

    public static readonly ShortcutCommand FindInPage = new(Kinds.FindInPage, name: "findInPage", ShortcutSection.Page,
        title: "Find in Page", symbol: "text.magnifyingglass", shortcuts: Everywhere(Character("f", Command)),
        whenPageUsesKeys: ShortcutPreference.UseBoth, actsOnPage: true,
        availableWhen: (_, page) => page is null || page.CanSearchUtility || page.HasDocument,
        perform: run => {
            if (run.PageAllows(facts => facts.CanSearchUtility, defaultWhenAbsent: false)) {
                run.Request(new PresentFindInPage(run.CommandPageId));
                return;
            }
            if (run.CommandPage is { HasDocument: true } page && page.Supports(EngineCapability.Find))
                run.Request(new PresentFindInPage(page.Id));
        });

    // Windows keyboards type + with Shift, so Windows zooms in on Ctrl and =, as its browsers do.
    public static readonly ShortcutCommand ZoomIn = new(Kinds.ZoomIn, name: "zoomIn", ShortcutSection.Page, title: "Zoom In",
        symbol: "plus.magnifyingglass", shortcuts: ElseOnWindows(Character("+", Command), Character("=", Command)),
        actsOnPage: true,
        availableWhen: (_, page) => page is null || (page.HasDocument && !page.HasDeveloperViewport),
        perform: PageZoomStep.In.Apply);

    public static readonly ShortcutCommand ZoomOut = new(Kinds.ZoomOut, name: "zoomOut", ShortcutSection.Page,
        title: "Zoom Out", symbol: "minus.magnifyingglass", shortcuts: Everywhere(Character("-", Command)),
        actsOnPage: true,
        availableWhen: (_, page) => page is null || (page.HasDocument && !page.HasDeveloperViewport),
        perform: PageZoomStep.Out.Apply);

    public static readonly ShortcutCommand ActualSize = new(Kinds.ActualSize, name: "actualSize", ShortcutSection.Page,
        title: "Actual Size", symbol: "1.magnifyingglass", shortcuts: Everywhere(Character("0", Command)),
        searchTerms: "reset zoom zero", actsOnPage: true,
        availableWhen: (_, page) => page is null || (page.HasDocument && !page.HasDeveloperViewport),
        perform: PageZoomStep.Reset.Apply);

    public static readonly ShortcutCommand CopyPageLink = new(Kinds.CopyPageLink, name: "copyPageLink", ShortcutSection.Page,
        title: "Copy Page Link", symbol: "link", shortcuts: Everywhere(Character("c", Command | Shift)),
        searchTerms: "copy url address clipboard", whenPageUsesKeys: ShortcutPreference.UseBoth, actsOnPage: true,
        availableWhen: (_, page) => page?.HasDocument ?? true,
        perform: run => {
            if (run.CommandPage?.CopiedLink(run) is { } link) run.Request(new CopyLinkUrls([link]));
        });

    public static readonly ShortcutCommand CopyPageLinkAsMarkdown = new(Kinds.CopyPageLinkAsMarkdown,
        name: "copyPageLinkAsMarkdown", ShortcutSection.Page, title: "Copy Page Link as Markdown", symbol: "link",
        shortcuts: ElseOnWindows(Character("c", Command | Option | Shift), windows: null),
        searchTerms: "copy url address markdown clipboard", whenPageUsesKeys: ShortcutPreference.UseBoth, actsOnPage: true,
        availableWhen: (_, page) => page?.HasDocument ?? true,
        perform: run => {
            if (run.CommandPage?.CopiedLink(run) is { } link) run.Request(new CopyLinkMarkdown(link));
        });

    public static readonly ShortcutCommand SharePage = new(Kinds.SharePage, name: "sharePage", ShortcutSection.Page,
        title: "Share Page", symbol: "square.and.arrow.up", menuTitle: "Share…",
        supportedOn: platform => platform.SupportsSystemShare, actsOnPage: true,
        availableWhen: (_, page) => page?.HasDocument ?? true,
        perform: run => {
            if (run.CommandPage is { } page && page.CopiedLink(run) is { } link) run.Request(new ShareHostPage(page.Id, link));
        });

    public static readonly ShortcutCommand ExportPDF = new(Kinds.ExportPDF, name: "exportPDF", ShortcutSection.Page,
        title: "Export as PDF", symbol: "square.and.arrow.down", menuTitle: "Export as PDF…",
        supportedOn: platform => platform.SupportsPdfExport, actsOnPage: true,
        availableWhen: (_, page) => page?.HasDocument ?? true,
        perform: run => {
            if (run.CommandPage is { HasDocument: true } page && page.Supports(EngineCapability.Pdf))
                run.Request(new ExportPageAsPdf(page.Id));
        });

    public static readonly ShortcutCommand SaveWebArchive = new(Kinds.SaveWebArchive, name: "saveWebArchive",
        ShortcutSection.Page, title: "Save Web Archive", symbol: "square.and.arrow.down", menuTitle: "Save Web Archive…",
        supportedOn: platform => platform.SupportsWebArchiveExport, actsOnPage: true,
        availableWhen: (_, page) => page?.HasDocument ?? true,
        perform: run => {
            if (run.CommandPage is { HasDocument: true } page && page.Supports(EngineCapability.WebArchive))
                run.Request(new SavePageAsWebArchive(page.Id));
        });

    public static readonly ShortcutCommand PrintPage = new(Kinds.PrintPage, name: "printPage", ShortcutSection.Page,
        title: "Print Page", symbol: "printer", shortcuts: Everywhere(Character("p", Command)), menuTitle: "Print…",
        supportedOn: platform => platform.SupportsPrinting,
        whenPageUsesKeys: ShortcutPreference.UseBoth, actsOnPage: true,
        availableWhen: (_, page) => page?.HasDocument ?? true,
        perform: run => {
            if (run.CommandPage is { HasDocument: true } page && page.Supports(EngineCapability.Print))
                run.Request(new PrintHostPage(page.Id));
        });

    // The Mac and iPad step through matches with Command-G, and Windows with
    // F3, as its browsers do. The Apple chords came after people could
    // customize, so they yield to keys someone already chose.
    public static readonly ShortcutCommand FindNext = new(Kinds.FindNext, name: "findNext", ShortcutSection.Page,
        title: "Find Next", symbol: "chevron.down", searchTerms: "next match search again",
        shortcuts: [
            new(DevicePlatform.Desktop, Character("g", Command), YieldsToOverrides: true),
            new(DevicePlatform.Mobile, Character("g", Command), YieldsToOverrides: true),
            new(DevicePlatform.Windows, Special(ShortcutSpecialKey.F3, ShortcutModifiers.None), YieldsToOverrides: false)
        ],
        availableWhen: (facts, page) => ShowingWebPage(facts, page) && (page?.CanFindAgain ?? true),
        actsOnPage: true, waitsInPaletteUntilAvailable: true,
        perform: run => {
            if (run.CommandPage is { HasDocument: true } page && page.Supports(EngineCapability.Find)
                && run.PageAllows(facts => facts.CanFindAgain)) {
                run.Request(new FindNextInPage(page.Id));
            }
        });

    public static readonly ShortcutCommand FindPrevious = new(Kinds.FindPrevious, name: "findPrevious", ShortcutSection.Page,
        title: "Find Previous", symbol: "chevron.up", searchTerms: "previous match search again back",
        shortcuts: [
            new(DevicePlatform.Desktop, Character("g", Command | Shift), YieldsToOverrides: true),
            new(DevicePlatform.Mobile, Character("g", Command | Shift), YieldsToOverrides: true),
            new(DevicePlatform.Windows, Special(ShortcutSpecialKey.F3, Shift), YieldsToOverrides: false)
        ],
        availableWhen: (facts, page) => ShowingWebPage(facts, page) && (page?.CanFindAgain ?? true),
        actsOnPage: true, waitsInPaletteUntilAvailable: true,
        perform: run => {
            if (run.CommandPage is { HasDocument: true } page && page.Supports(EngineCapability.Find)
                && run.PageAllows(facts => facts.CanFindAgain)) {
                run.Request(new FindPreviousInPage(page.Id));
            }
        });

    // Windows captures a page on Ctrl+Shift+S, the key Windows uses for it.
    public static readonly ShortcutCommand CapturePage = new(Kinds.CapturePage, name: "capturePage", ShortcutSection.Page,
        title: "Capture Page", symbol: "camera", searchTerms: "screenshot snapshot region selection image clipboard",
        shortcuts: [
            new(DevicePlatform.Desktop, Character("2", Command | Shift), YieldsToOverrides: true),
            new(DevicePlatform.Windows, Character("s", Command | Shift), YieldsToOverrides: false)
        ],
        requiredCapability: EngineCapability.ViewportCapture,
        supportedOn: platform => platform.SupportsPageCapture,
        availableWhen: (facts, page) => ShowingWebPage(facts, page) && (page?.CanCapture ?? true),
        whenPageUsesKeys: ShortcutPreference.UseBoth, actsOnPage: true,
        perform: run => {
            if (run.CommandPage is { HasDocument: true } page && page.Supports(EngineCapability.ViewportCapture)
                && run.PageAllows(facts => facts.CanCapture)) {
                run.Request(new TogglePageCapture(page.Id));
            }
        });

    public static readonly ShortcutCommand ClearSiteCookies = new(Kinds.ClearSiteCookies, name: "clearSiteCookies",
        ShortcutSection.Page, title: "Clear Cookies for This Site", symbol: "person.crop.circle.badge.xmark",
        searchTerms: "site data storage local session indexeddb service workers sign out delete remove",
        availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => run.CommandPage?.ClearSiteData(BrowsingDataCategory.SiteData, run));

    public static readonly ShortcutCommand ClearSiteCache = new(Kinds.ClearSiteCache, name: "clearSiteCache",
        ShortcutSection.Page, title: "Clear Cache for This Site", symbol: "trash",
        searchTerms: "cached images files empty delete remove",
        availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => run.CommandPage?.ClearSiteData(BrowsingDataCategory.Cache, run));

    // Each press opens the next extension's popup, the pinned ones from left to
    // right and then the others, and the press after the last closes it. It
    // came after people could customize, so it yields to keys someone chose.
    public static readonly ShortcutCommand OpenNextExtension = new(Kinds.OpenNextExtension, name: "openNextExtension",
        ShortcutSection.Page, title: "Open Next Extension", symbol: "puzzlepiece.extension",
        shortcuts: [
            new(DevicePlatform.Desktop, Character("e", Command), YieldsToOverrides: true),
            new(DevicePlatform.Windows, Character("e", Command), YieldsToOverrides: false)
        ],
        searchTerms: "extensions popup menu cycle pinned toolbar", requiredCapability: EngineCapability.Extensions,
        supportedOn: platform => platform.SupportsExtensionPopupCycling,
        availableWhen: (facts, page) => ShowingSpace(facts, page) && (page?.CanOpenNextExtension ?? true),
        actsOnPage: true, runsWithoutWindow: true,
        perform: run => {
            if (!run.IsShownSpaceLocked && run.PageAllows(facts => facts.CanOpenNextExtension))
                run.Request(new OpenNextExtension());
        });

    // Copies the page's title as it reads in the tab, without its address.
    public static readonly ShortcutCommand CopyPageTitle = new(Kinds.CopyPageTitle, name: "copyPageTitle", ShortcutSection.Page,
        title: "Copy Page Title", symbol: "textformat", searchTerms: "copy title name heading clipboard",
        availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => {
            if (run.CommandPage is { Live.Title: { Length: > 0 } title }) run.Request(new CopyPlainText(title));
        });

    // Shows the page's address as a code another device's camera reads, in
    // Site Controls.
    public static readonly ShortcutCommand ShowPageQRCode = new(Kinds.ShowPageQRCode, name: "showPageQRCode", ShortcutSection.Page,
        title: "Show QR Code", symbol: "qrcode", searchTerms: "qr code scan camera phone send link address",
        supportedOn: platform => platform.SupportsPageQrCode,
        availableWhen: ShowingWebPage, actsOnPage: true,
        perform: run => {
            if (run.CommandPage is { } page && page.CopiedLink(run) is { } link) run.Request(new ShowPageQrCode(page.Id, link));
        });

    // Opens the page's address in private browsing, which keeps nothing of
    // the visit. A private window has nowhere more private to send it.
    public static readonly ShortcutCommand OpenPageInPrivateWindow = new(Kinds.OpenPageInPrivateWindow,
        name: "openPageInPrivateWindow", ShortcutSection.Page, title: "Open Page in Private Window", symbol: "eyeglasses",
        searchTerms: "incognito private browsing open again",
        supportedOn: platform => platform.SupportsPrivateWindows,
        availableWhen: (facts, page) => ShowingWebPage(facts, page) && !facts.IsPrivate, actsOnPage: true,
        perform: run => {
            if (!run.IsPrivate && run.CommandPage is { HasDocument: true, DocumentAddress: { } url })
                run.Request(new OpenPrivateWindow(url));
        });

    #endregion
}
