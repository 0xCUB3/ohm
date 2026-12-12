import { type Snippet, untrack } from "svelte";

import {
    CanPreviewSpace,
    ChangeResponder,
    type FolderState,
    type SpaceLockChanged,
    type SpaceSettingsChanged,
    type SpaceState,
    type TabState,
} from "@ohm/contracts";

import { CoreAnswer } from "../core/CoreAnswer.svelte";
import { SpecialKey } from "../core/SpecialKey";
import { Portal } from "../Portal";
import type { Session } from "../Session";
import type { TabPictures } from "../switcher/TabPictures";
import { PreviewState, type ShownPreview } from "./PreviewState.svelte";

// #region Types

/** The sidebar and live tab readings the preview has to draw. */
export interface TabPreviewLayerProps {
    readonly session: Session;
    readonly space: SpaceState;
    readonly tabs: ReadonlyMap<string, TabState>;
    readonly shownTabId: string | null;
    readonly pagesByTab: ReadonlyMap<string, string>;
    readonly pictures: TabPictures;
    readonly enabled: boolean;
    readonly folderMembers: ReadonlyMap<string, readonly string[]>;
    readonly folderRow: Snippet<[TabState, PreviewState]>;
    onSelect(tabId: string): void;
}

// #endregion

/** The window's tab and folder hover previews, as the Mac's BrowserTabPreviewLayer. */
export class TabPreviewLayerModel extends ChangeResponder<CanPreviewSpace, boolean> {
    // #region Static Variables

    private static readonly arrowKey = /^Arrow/u;

    // #endregion

    // #region Variables

    private readonly sidebar: TabPreviewLayerProps;
    private readonly access: CoreAnswer<CanPreviewSpace>;
    private lastTyped: number;
    private readonly coverRight: number;

    /** The preview beside a row in the main sidebar. */
    public readonly outer: PreviewState;

    /** The preview beside a tab in the open folder card. */
    public readonly inner: PreviewState;

    /** Places the layer above the sidebar and page chrome. */
    public readonly mount: ReturnType<typeof Portal.to>;

    /** The target of the preview the pointer is on. */
    public readonly shown: ShownPreview | null;

    /** The current previewed tab, when the pointer is on a tab. */
    public readonly tab: TabState | undefined;

    /** The current previewed folder, when the pointer is on a folder. */
    public readonly folder: FolderState | undefined;

    /** The current tab targeted inside the folder's card. */
    public readonly nested: TabState | undefined;

    /** The current folder's tabs as the core publishes them in the sidebar. */
    public readonly folderTabs: readonly TabState[];

    /** The page bounds covered by the layer while the preview is showing. */
    public readonly area: DOMRect | undefined;

    /** The sidebar edge the outer preview sits beside. */
    public readonly edge: number;

    /** Where the cover begins next to the sidebar. */
    public readonly coverLeft: number;

    /** The cover's width inside the page area. */
    public get coveringWidth(): number {
        return Math.max(0, this.coverRight - this.coverLeft);
    }

    /** Whether the sidebar allows a preview beside its rows. */
    public get enabled(): boolean {
        return this.sidebar.enabled && this.access.freshFor(this.previewAccess) === true;
    }

    private get previewAccess(): CanPreviewSpace {
        return CanPreviewSpace({ workspaceId: this.sidebar.session.workspaceId, spaceId: this.sidebar.space.id });
    }

    /** Whether typing in the window should defer focusing the folder's search field. */
    public get recentlyTyped(): boolean {
        return performance.now() - this.lastTyped < 1000;
    }

    // #endregion

    // #region Constructors

    /** Follows this sidebar's rows and dismisses previews when the window leaves them. */
    public constructor(sidebar: TabPreviewLayerProps) {
        super();
        this.sidebar = sidebar;
        this.access = new CoreAnswer(sidebar.session, () => this.previewAccess, null, this);
        this.lastTyped = -Infinity;
        this.outer = PreviewState.shared;
        this.inner = new PreviewState();
        this.mount = Portal.to(() => document.querySelector(".browser-window"));
        this.shown = $derived(this.outer.shown);
        this.tab = $derived(this.shown?.subject.tab(this.shown.id, this.sidebar));
        this.folder = $derived(this.shown?.subject.folder(this.shown.id, this.sidebar));
        this.nested = $derived(
            this.inner.shown && this.folder ? this.sidebar.tabs.get(this.inner.shown.id) : undefined,
        );
        this.folderTabs = $derived(
            this.folder
                ? (this.sidebar.folderMembers.get(this.folder.id) ?? []).flatMap(
                      (id) => this.sidebar.tabs.get(id) ?? [],
                  )
                : [],
        );
        this.area = $derived.by(() => {
            if (!this.shown) return undefined;
            this.sidebar.session.coreVersion;
            return document.querySelector(".space-content")?.getBoundingClientRect();
        });
        this.edge = $derived(
            this.shown ? this.near(document.querySelector(".sidebar")?.getBoundingClientRect() ?? this.shown.row) : 0,
        );
        this.coverLeft = $derived(
            this.area
                ? this.sidebar.session.appearance.current.sidebarOnRight
                    ? this.area.left
                    : Math.max(this.area.left, this.edge)
                : 0,
        );
        this.coverRight = $derived(
            this.area
                ? this.sidebar.session.appearance.current.sidebarOnRight
                    ? Math.min(this.area.right, this.edge)
                    : this.area.right
                : 0,
        );
        $effect.pre(() => this.update());
        $effect(() => {
            void [this.sidebar.space.id, this.sidebar.shownTabId];
            untrack(() => this.close());
        });
        $effect(() => () => {
            this.outer.enabled = false;
            this.close();
        });
        $effect(() => this.listen());
    }

    // #endregion

    // #region Actions - Space access

    public override spaceLockChanged(change: SpaceLockChanged, question: CanPreviewSpace): boolean {
        return change.spaceId === question.spaceId;
    }

    public override spaceSettingsChanged(change: SpaceSettingsChanged, question: CanPreviewSpace): boolean {
        return change.spaceId === question.spaceId;
    }

    // #endregion

    // #region Actions - Cards

    /** Dismisses both visible cards. */
    public close(): void {
        this.inner.dismiss();
        this.outer.dismiss();
    }

    /** Hides both cards before selecting a result of the folder's search. */
    public select(tabId: string): void {
        this.close();
        this.sidebar.onSelect(tabId);
    }

    /** Reuses the pointer sample to tell both previews it has entered the page. */
    public pointerOnPage(event: PointerEvent): void {
        const point = { x: event.clientX, y: event.clientY };
        this.outer.pointerOnPage(point);
        this.inner.pointerOnPage(point);
    }

    /** The live page shown by this tab, if any. */
    public page(tabId: string): string | null {
        return this.sidebar.pagesByTab.get(tabId) ?? null;
    }

    /** The last picture the window kept of this tab. */
    public picture(tabId: string): string | null {
        return this.sidebar.pictures.picture(tabId);
    }

    /** Uses the outer card's near edge to place a preview inside the folder. */
    public nestedEdge(row: DOMRect): number {
        const card = this.outer.card;
        if (!card) return this.near(row);
        return this.sidebar.session.appearance.current.sidebarOnRight
            ? card.offsetLeft
            : card.offsetLeft + card.offsetWidth;
    }

    private near(rect: DOMRect): number {
        return this.sidebar.session.appearance.current.sidebarOnRight ? rect.left : rect.right;
    }

    private update(): void {
        const { appearance } = this.sidebar.session;
        const current = appearance.current;
        const enabled = this.enabled;
        this.outer.appearance = appearance;
        this.inner.appearance = appearance;
        this.outer.enabled = enabled;
        this.inner.enabled = enabled && current.previewsTabsOnHover;
        const shown = this.shown;
        if (!enabled || (shown && !((this.folder || this.tab) && shown.subject.allowed(current)))) this.close();
        if (!this.folder || !current.previewsTabsOnHover) {
            this.inner.dismiss();
            return;
        }
        if (!this.inner.shown) return;
        const nested = this.nested;
        if (!nested || !this.folderTabs.includes(nested)) this.inner.dismiss();
    }

    // #endregion

    // #region Actions - Input

    private listen(): () => void {
        const outside = (event: Event): void => this.outside(event);
        const key = (event: KeyboardEvent): void => this.key(event);
        const close = (): void => this.close();
        window.addEventListener("pointerdown", outside, true);
        window.addEventListener("wheel", outside, { capture: true, passive: true });
        window.addEventListener("keydown", key, true);
        window.addEventListener("blur", close);
        return () => {
            window.removeEventListener("pointerdown", outside, true);
            window.removeEventListener("wheel", outside, true);
            window.removeEventListener("keydown", key, true);
            window.removeEventListener("blur", close);
        };
    }

    private outside(event: Event): void {
        if (!(event.target instanceof Element && event.target.closest(".tab-preview"))) this.close();
    }

    private key(event: KeyboardEvent): void {
        const target = event.target;
        const input = target instanceof HTMLInputElement || (target instanceof HTMLElement && target.isContentEditable);
        if (input && event.key.length === 1) this.lastTyped = performance.now();
        if (
            (SpecialKey.returnKey.matches(event) || SpecialKey.space.matches(event)) &&
            target instanceof HTMLElement &&
            target.matches(".folder-preview-list .tab-row")
        ) {
            event.preventDefault();
            event.stopImmediatePropagation();
            target.click();
            return;
        }
        if (SpecialKey.escape.matches(event) && this.shown) {
            event.preventDefault();
            event.stopImmediatePropagation();
            this.close();
            return;
        }
        if (!TabPreviewLayerModel.arrowKey.test(event.key)) this.outside(event);
    }

    // #endregion
}
