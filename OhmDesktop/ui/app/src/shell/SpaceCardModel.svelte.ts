import { untrack } from "svelte";

import {
    NativeView,
    PagePhase,
    PagePresentation,
    type PageState,
    RestoreTabPage,
    type ShortcutBinding,
    type SpaceState,
    type TabState,
    TabSurface,
    WindowChromeLabel,
} from "@ohm/contracts";

import type { PaletteInteraction } from "../palette/PaletteInteraction.svelte";
import type { StartPageFocus } from "../palette/WindowPalette.svelte";
import type { Session } from "../Session";
import { SpacePager } from "../spaces/SpacePager";
import type { TabPictures } from "../switcher/TabPictures";
import type { CoreMenuPresenter } from "./ContextMenu/CoreMenuPresenter";
import type { MenuLayer } from "./ContextMenu/MenuLayer.svelte";
import type { ElementPicker } from "./ElementBlocking/ElementPicker.svelte";
import { PageCosmetics } from "./ElementBlocking/PageCosmetics.svelte";
import type { WindowInfoBars } from "./InfoBars/WindowInfoBars.svelte";
import type { ColumnCard } from "./PageColumnsModel.svelte";
import { NavigationFailureSubject } from "./PageFailure/NavigationFailureSubject";
import type { PageFailureSubject } from "./PageFailure/PageFailureSubject";
import { ProcessFailureSubject } from "./PageFailure/ProcessFailureSubject";
import type { WindowProcessFailures } from "./PageFailure/WindowProcessFailures.svelte";
import type { PageFindSession } from "./PageFindSession.svelte";
import { PagePresentationReading } from "./PagePresentationReading.svelte";
import { ShownPage } from "./ShownPage";
import type { WindowCommands } from "./WindowCommands";
import type { WindowFindPages } from "./WindowFindPages.svelte";
import type { LinkHoverSnapshot, WindowLinkHover } from "./WindowLinkHover.svelte";
import type { WindowPagePlacement } from "./WindowPagePlacement.svelte";

/** What the window lends each card it shows (`BrowserWindow`), read as it stands now. */
export interface CardHost {
    readonly session: Session;
    /** The window's per-page find sessions. */
    readonly finds: WindowFindPages;
    /** The window's per-page link hover previews. */
    readonly linkHover: WindowLinkHover;
    /** The window's pages whose engine couldn't create their view. */
    readonly processFailures: WindowProcessFailures;
    /** The bars the engine raised over the window's pages. */
    readonly infoBars: WindowInfoBars;
    readonly pictures: TabPictures;
    readonly pagePlacement: WindowPagePlacement;
    /** The tabs whose pages are being opened. */
    readonly opening: Set<string>;
    /** The Space the window is entering, which opens no remembered page until it shows a Start Page. */
    readonly entering: { readonly current: string | null };
    /** Whether a tab is taking a Peek's page, which no card opens another page for meanwhile. */
    readonly adopting: { readonly current: boolean };
    readonly entries: number;
    /** The window's command owner, which also hosts a Start Page's palette. */
    readonly commands: WindowCommands;
    readonly bindings: readonly ShortcutBinding[];
    /** Whether the overlay palette covers the cards. */
    readonly obscured: boolean;
    readonly isPrivate: boolean;
    readonly startPageFocus: StartPageFocus;
    /** The pages the window's own cards show, which another Space's preview leaves to them. */
    readonly livePageIds: ReadonlySet<string>;
    /** The workspace's Spaces, which Settings lists. */
    readonly spaces: readonly SpaceState[];
    /** The window's menus, which Settings' open on. */
    readonly menus: CoreMenuPresenter;
    /** The window's menu layer, which Getting Started's practice window opens its own menus on. */
    readonly menuLayer: MenuLayer;
}

/** Reactive inputs supplied to a Space card by its column row. */
export interface SpaceCardSource {
    readonly host: CardHost;
    readonly space: SpaceState;
    readonly tabId: string;
    readonly pages: readonly PageState[];
    readonly passive: boolean;
    readonly card: ColumnCard;
}

/**
 * Coordinates one card in a Space's column row: core presentation state,
 * automatic page restore, initial navigation, Start Page palette lifecycle,
 * native-view selection, find bar, and page prompts.
 */
export class SpaceCardModel {
    // #region Variables

    private readonly source: SpaceCardSource;
    private readonly presentation: { readonly current: PagePresentation | null };
    private focusRequest: number;

    /** The active Space id, memoized so unrelated Space updates do not recreate the palette. */
    private readonly spaceId = $derived.by(() => this.source.space.id);

    /** The tab currently shown by this card, if still present in its Space. */
    public readonly tab = $derived.by(() =>
        this.source.space.tabs.find((candidate) => candidate.id === this.source.tabId),
    );

    /** The engine page attached to this card's tab, or null. */
    public readonly page = $derived.by(
        () => this.source.pages.find((candidate) => candidate.tabId === this.source.tabId) ?? null,
    );

    /** Whether this card currently displays a Start Page. */
    public readonly showsStartPage = $derived.by(() => {
        const tab = this.tab;
        if (this.source.passive) {
            return !tab || tab.surface === TabSurface.startPage || (tab.surface === TabSurface.webPage && !this.page);
        }
        return this.presentation.current === PagePresentation.startPage;
    });

    /**
     * The failure this card shows in place of its page, as the Mac's
     * `BrowserWebPageFailureOverlay`: the page's failed navigation, or its
     * engine's failed view. Another Space's passing card shows what its page
     * stands at.
     */
    public readonly failure = $derived.by<PageFailureSubject | null>(() => {
        const page = this.page;
        if (!page) return null;
        const { core } = this.source.host.session;
        const failure = page.live.failure;
        const processFailed = this.source.host.processFailures.has(page.id);
        if (this.source.passive) {
            if (this.tab?.surface !== TabSurface.webPage) return null;
            if (failure) return new NavigationFailureSubject(core, page, failure);
            return processFailed ? new ProcessFailureSubject(page, this.source.host.processFailures) : null;
        }
        const presented = this.presentation.current;
        if (presented === PagePresentation.navigationFailure && failure) {
            return new NavigationFailureSubject(core, page, failure);
        }
        return presented === PagePresentation.processFailure
            ? new ProcessFailureSubject(page, this.source.host.processFailures)
            : null;
    });

    /** A live failed navigation still has its developer toolbar and page surface on the Mac. */
    public readonly developerFailure = $derived.by(() => {
        const { host, passive } = this.source;
        const page = this.page;
        const subject = this.failure;
        return host.session.shell &&
            !passive &&
            !this.isMirrored &&
            page?.phase === PagePhase.live &&
            subject instanceof NavigationFailureSubject
            ? { pageId: page.id, subject }
            : null;
    });

    /** Whether the failure takes the place of a document or is drawn over it. */
    public get failureReplacesPage(): boolean {
        const failure = this.failure?.failure;
        return !!failure && (failure.replacedDocument || !this.page?.live.url);
    }

    /** Whether this card should automatically open a page for its unloaded tab. */
    private readonly restoresPage = $derived.by(
        () => !this.source.passive && this.presentation.current === PagePresentation.automaticRestore,
    );

    /** Whether this card already has an engine page. */
    private readonly hasPage = $derived(this.page !== null);

    /** The focus request counter scoped to this card's tab. */
    private readonly focusCount = $derived.by(() => {
        if (this.source.host.startPageFocus.tabId === this.source.tabId) {
            this.focusRequest = this.source.host.startPageFocus.count;
        }
        return this.focusRequest;
    });

    /** The embedded palette backing this card's Start Page, or null when not on a Start Page. */
    public readonly palette = $derived.by<PaletteInteraction | null>(() => {
        if (!this.showsStartPage) return null;
        const standIn = this.source.passive && this.tab?.surface === TabSurface.webPage;
        const spaceId = this.spaceId;
        const tabId = this.source.tabId;
        const commands = this.source.host.commands;
        void this.focusCount;
        return untrack(() => commands.palette.forCard(spaceId, tabId, standIn));
    });

    /** Whether this card is the focused card in its column row. */
    private readonly focused = $derived.by(() => this.source.card.focused);

    /** Whether the Space pager is currently moving. */
    public readonly moving = $derived.by(() => !SpacePager.shared.read().phase.isAtRest);

    /** The native view shown in place of a web page, if any. */
    private get nativeView(): NativeView | null {
        const tab = this.tab;
        return tab?.surface === TabSurface.nativeView ? tab.nativeView : null;
    }

    /** Whether this card displays one of Ohm's built-in native views. */
    public get showsNative(): boolean {
        return !!this.tab && this.nativeView !== null;
    }

    /** Whether this card displays the Settings native view. */
    public get showsSettings(): boolean {
        return this.nativeView === NativeView.settings;
    }

    /** Settings starts with its session catalog in place. */
    public get drawsSettings(): boolean {
        return this.showsSettings && this.catalogsReady;
    }

    private catalogsReady = $state(false);

    /** Whether this card displays the Getting Started native view. */
    public get showsGettingStarted(): boolean {
        return this.nativeView === NativeView.gettingStarted;
    }

    /** Whether this card's tab names a native view unknown to this build. */
    public get showsUnknownNativeView(): boolean {
        return this.showsNative && !this.showsSettings && !this.showsGettingStarted;
    }

    /** The heading shown for an unsupported native view. */
    public get unsupportedNativeTitle(): string {
        return WindowChromeLabel.unsupportedNativeTabTitle.text;
    }

    /** The description shown for an unsupported native view. */
    public get unsupportedNativeDescription(): string {
        return WindowChromeLabel.unsupportedNativeTabDescription.text;
    }

    /** Whether the live view belongs to another window, as in BrowserMirroredPageContent. */
    public get isMirrored(): boolean {
        const { host } = this.source;
        const page = this.page;
        return (
            !!host.session.shell &&
            host.session.role.savesWindow &&
            page?.phase === PagePhase.live &&
            page.windowId !== host.session.windowId
        );
    }

    public get mirroredPicture(): string | null {
        return this.source.host.pictures.picture(this.source.tabId);
    }

    public readonly mirroredLabel = "Active in another window";
    public readonly mirroredHint = "Move this page here without reloading it.";

    /** The page id passed to `PageCard`, or null when showing a Start Page, native view, failure, or shared live page. */
    public get pageId(): string | null {
        if (this.showsNative || this.showsStartPage || this.failureReplacesPage || this.isMirrored) return null;
        const page = this.page;
        if (!page?.phase.holdsEnginePage) return null;
        if (!this.source.passive) return page?.id ?? null;
        return this.tab?.surface === TabSurface.webPage && page && !this.source.host.livePageIds.has(page.id)
            ? page.id
            : null;
    }

    /** Whether the Start Page embedded palette should take keyboard focus now. */
    public get startPageTakesFocus(): boolean {
        return this.source.card.focused && !this.source.passive && !this.moving;
    }

    /** The shortcut bindings handed to the Start Page while its palette is mounted. */
    public get startPageBindings(): readonly ShortcutBinding[] {
        return this.palette ? this.source.host.bindings : [];
    }

    /** The Space's tabs handed to the Start Page while its palette is mounted. */
    public get startPageTabs(): readonly TabState[] {
        return this.palette ? this.source.space.tabs : [];
    }

    /** The page whose engine bars the card shows over it, when it shows its page or the page's failure. */
    public get infoBarPageId(): string | null {
        if (this.source.passive || this.showsNative || this.showsStartPage) return null;
        return this.page?.id ?? null;
    }

    /** The active find session for this card's shown page, if any. */
    public get findSession(): PageFindSession | null {
        if (this.source.passive || !this.page || this.showsStartPage || this.failure) return null;
        return this.source.host.finds.read(this.page.id) ?? null;
    }

    /** The visible link hover preview for this card's shown page, if any. */
    public get linkHover(): LinkHoverSnapshot | null {
        if (this.source.passive || this.source.host.obscured || !this.page || this.showsStartPage || this.showsNative)
            return null;
        return this.source.host.linkHover.stateFor(this.page.id);
    }

    /** The element picker running in this card's shown page, whose bar floats over it, if any. */
    public get elementPicker(): ElementPicker | null {
        if (this.source.passive || !this.page || this.showsStartPage) return null;
        return PageCosmetics.of(this.source.host.session)?.picker(this.page.id) ?? null;
    }

    // #endregion

    // #region Constructors

    /** Creates the Space card model and wires restore, navigation, and palette lifecycle effects. */
    public constructor(source: SpaceCardSource) {
        this.source = source;
        const session = untrack(() => source.host.session);
        this.catalogsReady = session.readyCatalogs !== null;
        if (!this.catalogsReady) {
            void session.catalogs.then(
                () => (this.catalogsReady = true),
                () => undefined,
            );
        }
        this.focusRequest = 0;
        this.presentation = new PagePresentationReading(
            untrack(() => this.source.host.session.core),
            () => ({
                surface: this.tab?.surface ?? null,
                hasPage: this.hasPage,
                hasNavigationFailure: !!this.page?.live.failure,
                hasProcessFailure: !!this.page && this.source.host.processFailures.has(this.page.id),
                restoresUnloaded: !this.source.host.session.state.windows
                    .get(this.source.host.session.windowId)
                    ?.cards.find((cards) => cards.spaceId === this.spaceId)
                    ?.heldUnloadedTabIds.includes(this.source.tabId),
            }),
        );

        $effect(() => this.restoreUnloadedPage());
        $effect(() => this.disposePalette());
        $effect(() => this.focusStartPageWhenFocused());
    }

    // #endregion

    // #region Actions - Mirrored page

    public claimPage(): void {
        const page = this.page;
        if (page && this.isMirrored) this.source.host.pagePlacement.claim(page.id);
    }

    // #endregion

    // #region Actions - Lifecycle

    private restoreUnloadedPage(): void {
        const restores = this.restoresPage;
        const hasPage = this.hasPage;
        const spaceId = this.spaceId;
        const tabId = this.source.tabId;
        // A failed handoff releases the transient page, leaving the tab free to restore.
        if (restores && !hasPage) void this.source.pages;
        void this.source.host.entries;
        untrack(() => {
            const { session, opening, entering, adopting } = this.source.host;
            if (
                !restores ||
                hasPage ||
                opening.has(tabId) ||
                session.closing.current ||
                entering.current === spaceId ||
                adopting.current
            ) {
                return;
            }
            opening.add(tabId);
            void session.core
                .send(
                    RestoreTabPage({
                        pageId: crypto.randomUUID(),
                        workspaceId: session.workspaceId,
                        spaceId,
                        tabId,
                        windowId: session.windowId,
                    }),
                )
                .catch(() => undefined)
                .finally(() => opening.delete(tabId));
        });
    }

    private disposePalette(): () => void {
        const model = this.palette;
        return () => model?.close();
    }

    private focusStartPageWhenFocused(): void {
        if (
            !this.source.passive &&
            this.focused &&
            this.showsStartPage &&
            document.activeElement instanceof HTMLEmbedElement
        ) {
            requestAnimationFrame(() => {
                if (document.activeElement instanceof HTMLEmbedElement) ShownPage.focus();
            });
        }
    }

    // #endregion
}
