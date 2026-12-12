import { untrack } from "svelte";

import {
    type AddressLines,
    AppearanceNumber,
    AssignOfferedWindow,
    type CommandContext,
    CompleteOfferedWindow,
    InterfaceLayoutDirection,
    messageOfRejection,
    MovePage,
    MovePageToWindow,
    Navigate,
    OpenQuickWindowPage,
    PagePhase,
    type PageState,
    PeekDestinationMenu,
    PeekLabel,
    PromoteTransientPage,
    readEnginePresentation,
    ReleaseQuickWindowPage,
    RememberQuickWindowSpace,
    SpacePickerLabel,
    type SpaceState,
    SpaceWell,
    TabPlacement,
    TextFormat,
    WindowToReopen,
    WireReader,
} from "@ohm/contracts";
import {
    CoreFailure,
    CoreRejection,
    CoreStatus,
    type ShellCloseReason,
    type ShellFrame,
    type ShellTransport,
} from "@ohm/core-client";

import { BrandColorStyle } from "../appearance/BrandColorStyle";
import { Browsing } from "../core/Browsing";
import type { Session } from "../Session";
import { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
import { DeveloperCaptures } from "../shell/DeveloperTools/DeveloperCaptures";
import { DeveloperTools } from "../shell/DeveloperTools/DeveloperTools";
import { DocumentFocus } from "../shell/DocumentFocus";
import { EmbeddedPageSurfaces } from "../shell/EmbeddedPageSurfaces";
import { WindowExtensionPopups } from "../shell/ExtensionActions/WindowExtensionPopups.svelte";
import { PageExports } from "../shell/PageExports";
import { NavigationFailureSubject } from "../shell/PageFailure/NavigationFailureSubject";
import { PageFullscreen } from "../shell/PageFullscreen";
import { PageZoom } from "../shell/PageZoom.svelte";
import { PopupWindowPresentation } from "../shell/PopupWindowPresentation.svelte";
import { ExternalApplicationPrompts } from "../shell/prompts/ExternalApplicationPrompts.svelte";
import { WindowQuestions } from "../shell/questions/WindowQuestions.svelte";
import { ReaderModeControl } from "../shell/ReaderMode/ReaderModeControl";
import { WindowReaderMode } from "../shell/ReaderMode/WindowReaderMode.svelte";
import { WindowShareSources } from "../shell/ScreenSharing/WindowShareSources.svelte";
import { PageAddressLoads } from "../shell/Sidebar/PageAddressLoads.svelte";
import { WindowFrameState } from "../shell/WindowFrameState";
import { WindowWebNotifications } from "../shell/WindowWebNotifications.svelte";
import { WindowNotices } from "../WindowNotices";
import { QuickWindowActionPerformer } from "./QuickWindowActionPerformer";
import { QuickWindowPalette } from "./QuickWindowPalette.svelte";
import type { QuickWindowRequest } from "./QuickWindowRequest";
import { QuickWindowShortcuts } from "./QuickWindowShortcuts.svelte";
import { QuickWindowSidePanels } from "./QuickWindowSidePanels";
import { QuickWindowStill } from "./QuickWindowStill.svelte";
import { TransientActivityClock } from "./TransientActivityClock";

// #region Types

/** How a Quick Window closes: whether its page goes to the archive, and whether the app a link came from gets the focus back. */
interface QuickWindowClose {
    readonly archives: boolean;
    readonly returnsFocus: boolean;
    readonly nativeReason?: ShellCloseReason;
}

// #endregion

/**
 * A Quick Window, as the Mac's `BrowserQuickWindowModel`: one page of a Space
 * in a compact window beside the browser window it came from. Its bar holds
 * the page's navigation, its address, which edits in the palette, and Open In,
 * which keeps the page as a tab of a Space. Closing it files the page in the
 * Space's archive, as does going unused for as long as the person's archive
 * policy allows; a page that closes itself, as a sign-in window's does once
 * it is done, closes it and keeps nothing. The window is no window of the
 * core's: its commands and menus speak for its own page, under the identity
 * the shell gives it.
 */
export class QuickWindowModel {
    // #region Static Variables

    private static readonly text = TextFormat.shared;
    private static readonly handoffTimeout = 10_000;

    // #endregion

    // #region Variables

    public readonly zoom: PageZoom;

    public readonly session: Session;
    public readonly request: QuickWindowRequest;
    public readonly shell: ShellTransport;
    public readonly extensionPopups: WindowExtensionPopups;
    public readonly fullscreen: PageFullscreen;
    public readonly shareSources: WindowShareSources;
    public readonly questions: WindowQuestions;
    public readonly browsing: Browsing;

    /** Menus the core answers for this window, such as Open In's Spaces. */
    public readonly menus: CoreMenuPresenter;

    /** The palette its address edits in. */
    public readonly palette: QuickWindowPalette;

    public readonly reader: WindowReaderMode;
    public readonly still: QuickWindowStill;

    public readonly readerControl = $derived.by(() =>
        this.pageId ? new ReaderModeControl(this.session, this, this.pageId) : null,
    );

    private readonly clock: TransientActivityClock;
    private readonly addressLoads: PageAddressLoads;
    private readonly notifications: WindowWebNotifications;
    public pageHost: HTMLElement | undefined;
    private closing = $state(false);
    private promoted = false;
    private promoting = $state(false);
    private attachingAdoptedPage = false;
    private ownedPageId: string | null = null;

    /** The window's page: the one the core adopted for a popup, or one of its own once it has opened. */
    public pageId = $state<string | null>(null);

    /** The Space the window browses. */
    public readonly spaceId: string;

    /** The Space, once this window's read model holds it. */
    public readonly space: SpaceState | null = $derived.by(
        () => this.session.state.workspaces.get(this.request.workspaceId)?.spaces.get(this.spaceId) ?? null,
    );

    public readonly page: PageState | null = $derived.by(() =>
        this.pageId ? (this.session.state.pages.get(this.pageId) ?? null) : null,
    );

    /** The page this Quick Window still shows, until it becomes a tab. */
    public readonly livePageIds = $derived(new Set(this.page?.tabId === null ? [this.page.id] : []));

    private readonly backdrop: readonly SpaceState[] = $derived(this.space ? [this.space] : []);

    /** The failure the page surface shows, as the Mac's Quick Window does through BrowserWebContentView. */
    public readonly failure = $derived.by(() => {
        const page = this.page;
        const failure = page?.live.failure;
        return page && failure ? new NavigationFailureSubject(this.session.core, page, failure) : null;
    });

    /** Whether the failed load left a document to show behind the failure. */
    public get failureReplacesPage(): boolean {
        const failure = this.failure?.failure;
        return !!failure && (failure.replacedDocument || !this.page?.live.url);
    }

    /** A page that closed itself, or that its engine closed, which takes the window with it. */
    private readonly pageGone: boolean = $derived.by(() => {
        const pageId = this.pageId ?? this.request.pageId;
        if (!pageId) return false;
        const state = this.session.state;
        return state.closedTransientPages.has(pageId) || !state.pages.has(pageId);
    });

    /** The window's frame, whose active state holds the archive's wait. */
    public get frame(): ShellFrame {
        return WindowFrameState.frameOf(this.shell);
    }

    /** The page and toolbar share the window's top gap; its other edges follow the window border. */
    public get pageInset(): string {
        return `${this.session.appearance.current.windowBorderWidth}px`;
    }

    public get borderless(): boolean {
        return this.session.appearance.current.isBorderless;
    }

    /** The page seam grows with the chosen frame thickness. */
    public get pageSeam(): string {
        const width = this.session.appearance.current.windowBorderWidth;
        return `calc(var(--page-seam) * ${width / AppearanceNumber.windowBorderWidth.standard})`;
    }

    public get address(): string {
        const live = this.page?.live;
        return live?.address ?? live?.url ?? "";
    }

    public get displayAddress(): AddressLines | null {
        return this.page?.live.displayAddress ?? null;
    }

    public get secure(): boolean {
        return this.page?.live.security.isSecure ?? false;
    }

    public get loading(): boolean {
        return this.page?.live.isLoading ?? false;
    }

    public get progress(): number {
        const page = this.page;
        return page ? this.addressLoads.fill(page) : 0;
    }

    /** Whether the window's text reads light over its Space's colours, or over the window's own without one. */
    public get readsLight(): boolean {
        const space = this.space;
        return space ? this.session.paints.toneOf(space).readsLight : !this.session.appearance.readsDark;
    }

    /** The Space's accent, which fills the address while the page loads; none without the Space. */
    public get accent(): string | undefined {
        const space = this.space;
        return space ? BrandColorStyle.css(this.session.paints.of(space).primary) : undefined;
    }

    /** The Space's background, which tints Open In as it tints a Peek's; none without the Space. */
    public get destinationTint(): string | undefined {
        const well = this.space?.settings.paint.wells[SpaceWell.background.slot];
        return well ? BrandColorStyle.css(well.picked.colors[0]) : undefined;
    }

    /** Whether Open In's text reads light over its tint. */
    public get destinationReadsLight(): boolean {
        return this.space?.settings.paint.wells[SpaceWell.background.slot]?.textTone.readsLight ?? false;
    }

    /** The Space, as the window's backdrop draws it, or none without it. */
    public get backdropSpaces(): readonly SpaceState[] {
        return this.backdrop;
    }

    /** What Open In names: the Space the page would be kept in. */
    public get destination(): string {
        return this.space?.settings.name ?? SpacePickerLabel.space.text;
    }

    /** The toolbar names a Space when it has one, as BrowserPeekDestinationPrimaryButton does. */
    public get destinationTitle(): string {
        return this.space ? this.destinationHelp : PeekLabel.openIn.text;
    }

    /** Open In's help, naming the Space. */
    public get destinationHelp(): string {
        return QuickWindowModel.text.format(PeekLabel.openInSpace.text, [this.destination]);
    }

    /** Whether Open In may keep the page: it has one, and it isn't being kept already. */
    public get canKeep(): boolean {
        return this.page !== null && !this.promoting && !this.closing;
    }

    // #endregion

    // #region Constructors

    /** Opens the window over `session`, whose `quick` request it shows; make it while the window's component initializes. */
    public constructor(session: Session, menuLayer: MenuLayer) {
        const request = session.quick;
        const shell = session.shell;
        // Boot opens a Quick Window's session only with its request and inside Ohm's shell.
        if (!request || !shell) throw new Error("A Quick Window opens only inside Ohm, with what it shows.");
        this.session = session;
        this.shareSources = new WindowShareSources(session);
        this.questions = new WindowQuestions(session);
        this.questions.present(new ExternalApplicationPrompts(session, (pageId) => this.pageId === pageId));
        this.request = request;
        this.shell = shell;
        this.fullscreen = new PageFullscreen(shell);
        this.spaceId = request.spaceId;
        this.extensionPopups = new WindowExtensionPopups(session, this);
        this.browsing = new Browsing(session);
        this.menus = new CoreMenuPresenter(session, this, menuLayer);
        this.palette = new QuickWindowPalette(this);
        this.reader = new WindowReaderMode(session, this);
        this.zoom = new PageZoom(session, this);
        this.still = new QuickWindowStill(session.core);
        this.addressLoads = new PageAddressLoads();
        this.notifications = new WindowWebNotifications(session);
        this.clock = new TransientActivityClock(() => void this.close({ archives: true, returnsFocus: false }));
        $effect(() => this.clock.follow(this.session.state.links?.archivePolicy.lifetime ?? null));
        $effect(() => this.clock.use(this.frame.active));
        $effect(() => {
            void this.page?.live.url;
            untrack(() => this.clock.recordActivity());
        });
        $effect(() => () => this.clock.stop());
        $effect(() => untrack(() => this.start()));
        $effect(() => this.followAdoption());
        $effect(() => {
            if (this.pageGone)
                untrack(() => void this.finishClose({ archives: false, returnsFocus: this.frame.active }));
        });
        // A window this window's page asks for opens as another Quick Window, over this one.
        new PopupWindowPresentation(session, (sourcePageId) => sourcePageId === this.pageId);
        const performer = new QuickWindowActionPerformer(this);
        $effect(() => session.state.platformActions.attach(session.shellWindowId, performer, new DocumentFocus()));
        new QuickWindowShortcuts(this);
    }

    // #endregion

    // #region Actions - Opening

    /** Hears the window's close, and opens its page unless the core adopted one for it. */
    private start(): () => void {
        const closeRequested: NonNullable<ShellTransport["onCloseRequested"]> = (_last, _stack, _pages, reason) =>
            this.closeRequested(reason);
        this.shell.onCloseRequested = closeRequested;
        const sidePanels = new QuickWindowSidePanels();
        this.shell.onPresentation = (bytes) => {
            const presentation = readEnginePresentation(new WireReader(bytes));
            this.reader.respond(presentation);
            this.notifications.respond(presentation);
            this.shareSources.respond(presentation);
            sidePanels.respond(presentation);
            this.addressLoads.respond(presentation);
            this.still.respond(presentation);
            DeveloperCaptures.shared.respond(presentation);
            DeveloperTools.of(this.session).respond(presentation);
            PageExports.shared.respond(presentation);
        };
        if (!this.request.pageId) void this.openOwnPage();
        return (): void => {
            if (this.shell.onCloseRequested === closeRequested) this.shell.onCloseRequested = undefined;
            this.shell.onPresentation = undefined;
        };
    }

    private followAdoption(): void {
        const pageId = this.request.pageId;
        if (!pageId || this.attachingAdoptedPage) return;
        const state = this.session.state;
        if (!state.adoptedWindows.has(pageId) || state.pages.get(pageId)?.phase !== PagePhase.live) return;
        this.attachingAdoptedPage = true;
        untrack(() => void this.takeAdoptedPage(pageId));
    }

    private async takeAdoptedPage(pageId: string): Promise<void> {
        const { core, shellWindowId } = this.session;
        const signal = AbortSignal.timeout(QuickWindowModel.handoffTimeout);
        try {
            if (!core.state.adoptedWindows.get(pageId)?.shellWindowId)
                await core.send(AssignOfferedWindow({ pageId, shellWindowId }), signal);
            if (core.state.adoptedWindows.get(pageId)?.shellWindowId === shellWindowId) {
                this.ownedPageId = pageId;
                if (this.closing) {
                    await this.release(pageId);
                    return;
                }
                if (await core.request(MovePageToWindow({ pageId, windowId: shellWindowId }), signal)) {
                    if (this.closing) return;
                    await core.send(CompleteOfferedWindow({ pageId, shellWindowId }), signal);
                    const surface = await EmbeddedPageSurfaces.shared.pageContentId(this.session, pageId, signal);
                    if (this.closing) return;
                    if (surface) {
                        this.pageId = pageId;
                        return;
                    }
                }
            }
        } catch {
            // The claim may have succeeded even if its reply was lost.
            if (!this.ownedPageId) void this.release(pageId);
        }
        await this.close({ archives: false, returnsFocus: false });
    }

    /** Opens the window's own page, which loads what the person asked for, or starts in its address when empty. */
    private async openOwnPage(): Promise<void> {
        const { core, workspaceId, shellWindowId } = this.session;
        const { windowId } = this.request;
        const restoresPage = core.state.pages.has(shellWindowId);
        this.ownedPageId = shellWindowId;
        try {
            await core.send(
                OpenQuickWindowPage({ shellWindowId, workspaceId, spaceId: this.spaceId, windowId }),
                AbortSignal.timeout(QuickWindowModel.handoffTimeout),
            );
        } catch {
            await this.close({ archives: false, returnsFocus: this.frame.active });
            return;
        }
        if (this.closing) {
            await this.release(shellWindowId);
            return;
        }
        this.pageId = shellWindowId;
        if (restoresPage) return;
        const input = this.request.input;
        if (input) {
            void core.send(Navigate({ pageId: shellWindowId, input })).catch(() => undefined);
            return;
        }
        // An empty Quick Window starts in its address, as the Mac's focuses its field.
        requestAnimationFrame(() => this.palette.toggle());
    }

    /** Opens an empty Quick Window beside this one, in its Space, as the Mac's `openQuickWindowBesideKeyQuickWindow`. */
    public openBeside(spaceId: string | null): void {
        void this.request.emptied(spaceId ?? this.spaceId).open(this.shell);
    }

    // #endregion

    // #region Actions - Activity

    /** The person worked the window, which restarts the archive's wait. */
    public recordActivity(): void {
        this.clock.recordActivity();
    }

    // #endregion

    // #region Actions - Commands

    /** The context of a command run in the window now, which names its own window and page. */
    public current(): CommandContext {
        return this.forPage(this.pageId);
    }

    /** The context for a control bound to the Quick Window's page. */
    public forPage(pageId: string | null): CommandContext {
        const page = pageId ? this.session.state.pages.get(pageId) : undefined;
        const hasDocument = !!page && page.live.url !== null;
        const reader = this.reader.state(pageId);
        return {
            windowId: this.session.shellWindowId,
            pageId,
            layoutDirection: document.documentElement.matches(":dir(rtl)")
                ? InterfaceLayoutDirection.rightToLeft
                : InterfaceLayoutDirection.leftToRight,
            pageFacts: {
                hasDocument,
                currentZoom: pageId ? this.zoom.factor(pageId) : null,
                canToggleReaderMode: reader.canToggle,
                isReaderModeActive: reader.isActive,
                canFindAgain: false,
                canSearchUtility: false,
                ...DeveloperTools.of(this.session).facts(pageId),
                canOpenNextExtension: this.extensionPopups.canOpen(pageId),
                canAddToHomeScreen: false,
                canHideToolbar: false,
            },
            selectionRevision: null,
        };
    }

    /** Gives the keyboard back to the Quick Window's embedded page. */
    public focusPage(): void {
        this.pageHost?.querySelector<HTMLEmbedElement>(".page-frame")?.focus();
    }

    /** Asks the window to close, as its button and Alt+F4 do. */
    public requestClose(): void {
        void this.shell.window("requestClose");
    }

    // #endregion

    // #region Actions - Keeping

    /** Keeps the page as a tab of the Space the window browses, as Open In does. */
    public keepHere(): void {
        void this.keep(this.spaceId);
    }

    /** Opens the core's list of Spaces the page may be kept in, below Open In's chevron. */
    public chooseDestination(button: HTMLElement): void {
        this.recordActivity();
        this.menus.openBelow(button, PeekDestinationMenu({ workspaceId: this.request.workspaceId }), 4);
    }

    /**
     * Keeps the page as a tab of `spaceId`, which the browser window then
     * shows, as the Mac's `promote`: the tab takes the live page where it
     * can, or loads it afresh. The window closes, keeping nothing more, and
     * a page kept in another Space remembers that Space for its site.
     */
    public async keep(spaceId: string): Promise<void> {
        const pageId = this.pageId;
        if (!pageId || this.promoting || this.closing) return;
        this.promoting = true;
        const { core, workspaceId } = this.session;
        const url = this.page?.live.url ?? null;
        try {
            await this.still.hold(pageId, this.pageHost);
            if (this.closing) return;
            const windowId = await this.browserForPromotion();
            if (!windowId || this.closing) return;
            await core.send(
                PromoteTransientPage({ workspaceId, windowId, pageId, spaceId, placement: TabPlacement.current }),
            );
            const outcome = core.state.promotedTransientPages.get(pageId);
            if (!outcome) return;
            this.promoted = true;
            if (spaceId !== this.request.spaceId && url && core.state.links?.remembersSpaceBySite) {
                void core.send(RememberQuickWindowSpace({ url, spaceId })).catch(() => undefined);
            }
            if (outcome.adoptsPage) {
                const moved = await this.moveToTab(pageId, workspaceId, spaceId, outcome.tabId, windowId);
                if (moved) {
                    this.ownedPageId = null;
                    this.pageId = null;
                }
            }
            void this.shell.focusWindow(windowId.toUpperCase()).catch(() => undefined);
            await this.finishClose({ archives: false, returnsFocus: false });
        } catch (error) {
            // A refused promotion leaves the window as it was.
            if (!(error instanceof CoreRejection)) throw error;
        } finally {
            this.promoting = false;
            if (!this.closing) {
                this.still.reset();
                this.clock.recordActivity();
                if (this.pageGone) await this.close({ archives: false, returnsFocus: this.frame.active });
            }
        }
    }

    /** Finds or opens the browser window that will show a standalone Quick Window's new tab. */
    private async browserForPromotion(): Promise<string | null> {
        const { core } = this.session;
        const { windowId } = this.request;
        if (windowId && core.state.windows.has(windowId)) return windowId;
        if (this.request.isPrivate) return null;
        const stack = await this.shell.browserWindowStack();
        const target = await core.query(WindowToReopen({ windowIds: stack.map((id) => id.toLowerCase()) }));
        if (!target.opensWindow) return target.windowId;
        const opened = await this.shell.reopenWindow(target.windowId);
        return opened.status === CoreStatus.ok ? this.waitForBrowser(target.windowId) : null;
    }

    private async waitForBrowser(windowId: string): Promise<string | null> {
        const { state } = this.session.core;
        return new Promise((resolve) => {
            const finish = (found: string | null): void => {
                stop();
                clearTimeout(timeout);
                resolve(found);
            };
            const found = (): void => {
                if (state.windows.has(windowId)) finish(windowId);
            };
            const stop = state.subscribe(found);
            const timeout = setTimeout(() => finish(null), QuickWindowModel.handoffTimeout);
            found();
        });
    }

    private async moveToTab(
        pageId: string,
        workspaceId: string,
        spaceId: string,
        tabId: string,
        windowId: string,
    ): Promise<boolean> {
        const { core } = this.session;
        const signal = AbortSignal.timeout(QuickWindowModel.handoffTimeout);
        try {
            if (!(await core.request(MovePageToWindow({ pageId, windowId }), signal))) return false;
            await core.send(MovePage({ pageId, workspaceId, spaceId, tabId, windowId }), signal);
            return true;
        } catch {
            return false;
        }
    }

    // #endregion

    // #region Actions - Closing

    /** A person's close keeps the page in the archive and returns focus to the source app. */
    private closeRequested(reason: ShellCloseReason): void {
        if (this.promoting && reason.asksPerson) {
            void this.shell.cancelClose().catch(() => undefined);
            return;
        }
        const keepsInArchive = !this.promoted && !this.promoting;
        void this.finishClose({
            archives: keepsInArchive,
            returnsFocus: reason.asksPerson && keepsInArchive && this.frame.active,
            nativeReason: reason,
        });
    }

    /**
     * Closes the window: its page goes to the archive when `archives`, as the
     * Mac's `releaseForDismissal` files it, then goes. A window another app's
     * link opened gives that app the focus back when `returnsFocus`.
     */
    private async close(how: QuickWindowClose): Promise<void> {
        if (this.promoting) return;
        await this.finishClose(how);
    }

    private async finishClose(how: QuickWindowClose): Promise<void> {
        if (this.closing) return;
        this.closing = true;
        this.session.closing.current = true;
        const { core, shellWindowId } = this.session;
        const offered = this.request.pageId;
        const claimed = offered && core.state.adoptedWindows.get(offered)?.shellWindowId === shellWindowId;
        const pageId = this.ownedPageId ?? (claimed ? offered : null);
        if (pageId) {
            if (!this.promoted && !this.promoting) await this.still.hold(pageId, this.pageHost).catch(() => undefined);
            if (how.archives) {
                try {
                    if (how.nativeReason?.asksPerson) {
                        const held = await this.shell.holdClose();
                        if (held.status !== CoreStatus.ok)
                            throw new CoreFailure(held.status, "Holding the closing window");
                    }
                    await this.archive(pageId);
                } catch (error) {
                    if ((!how.nativeReason || how.nativeReason.asksPerson) && !this.pageGone) {
                        await this.shell.cancelClose().catch(() => undefined);
                        if (!this.pageGone) {
                            this.closing = false;
                            this.session.closing.current = false;
                            this.still.reset();
                            this.clock.recordActivity();
                            const message = error instanceof CoreRejection ? messageOfRejection(error.rejection) : null;
                            if (message) WindowNotices.shared.postFailure(message);
                            return;
                        }
                    }
                }
            } else {
                void this.release(pageId);
            }
        }
        this.clock.stop();
        await this.shell.close({ returnsFocus: how.returnsFocus }).catch(() => undefined);
    }

    private async archive(pageId: string): Promise<void> {
        const { core, shellWindowId } = this.session;
        const intent = ReleaseQuickWindowPage({ pageId, shellWindowId, archives: true });
        try {
            await core.send(intent, AbortSignal.timeout(QuickWindowModel.handoffTimeout));
        } catch (error) {
            if (this.pageGone) return;
            if (error instanceof CoreRejection) throw error;
            // This frame may have missed the only reply carrying the removal.
            // Releasing an already archived page is a no-op in the core.
            await core.send(intent, AbortSignal.timeout(QuickWindowModel.handoffTimeout));
        }
    }

    private async release(pageId: string): Promise<void> {
        const { core, shellWindowId } = this.session;
        await core.send(ReleaseQuickWindowPage({ pageId, shellWindowId, archives: false })).catch(() => undefined);
    }

    // #endregion
}
