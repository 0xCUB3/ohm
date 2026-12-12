import { untrack } from "svelte";
import { innerWidth } from "svelte/reactivity/window";

import {
    DesignLayout,
    DesignOpacity,
    type RecentTabItem,
    RecentTabLabel,
    RecentTabs,
    ShowTab,
    type SpaceState,
    type TabState,
    TextFormat,
} from "@ohm/contracts";
import { motion, spacing } from "@ohm/design";

import type { PresenceOptions } from "../animation/MotionTypes";
import { Timed } from "../animation/Timed";
import { KeyboardKey } from "../core/KeyboardKey";
import type { Session } from "../Session";
import { RecentTabHighlight } from "./RecentTabHighlight";
import { RecentTabHold, type SwitcherControls, type SwitcherStart } from "./RecentTabHold.svelte";
import { RecentTabKey } from "./RecentTabKey";
import type { TabPictures } from "./TabPictures";

// #region Types

/** The window's read model and ownership of the held shortcut. */
export interface RecentTabPanelProps {
    readonly session: Session;
    readonly spaces: readonly SpaceState[];
    readonly pagesByTab: ReadonlyMap<string, string>;
    readonly pictures: TabPictures;
    readonly start: SwitcherStart;
    register(controls: SwitcherControls | null): void;
    onEnd(): void;
}

// #endregion

/** The held recent-tab switcher and its panel, as on the Mac's RecentTabSwitcherModel. */
export class RecentTabPanel implements SwitcherControls {
    // #region Static Variables

    private static readonly text = TextFormat.shared;
    private static readonly digit = /^[1-5]$/;

    // #endregion

    // #region Variables

    private readonly window: RecentTabPanelProps;
    private readonly highlightMotion = new RecentTabHighlight();
    public ring = $state<HTMLElement>();
    private items: readonly RecentTabItem[] | null;
    private index: number;
    private shown: boolean;
    public ended = $state(false);
    private commitsWhenListed: boolean;
    private earlySteps: number;
    private pointer: { x: number; y: number; moved: boolean } | null;
    private readonly shownTabId: string | undefined;
    private readonly tabsById: ReadonlyMap<string, TabState>;
    private readonly spacesById: ReadonlyMap<string, SpaceState>;
    /** The core's items, in the order the panel reads and draws them. */
    public readonly list: readonly RecentTabItem[];

    private readonly mixesSpaces: boolean;
    private readonly spokenTitles: readonly string[];
    private readonly widths: readonly number[];
    private readonly naturalWidth: number;
    private readonly scale: number;

    /** Whether the held panel can show now. */
    public readonly isOpen: boolean;

    /** Whether the panel has a card to highlight. */
    public readonly hasCards: boolean;

    /** The panel width after it fits to the window. */
    public readonly width: number;

    /** The panel height after it fits to the window. */
    public readonly height: number;

    /** The CSS scale, when the panel needs to fit the window. */
    public readonly scaleTransform: string | undefined;

    /** What assistive technologies announce when the highlight changes. */
    public readonly announcement: string;

    /** The layer fades as BrowserRecentTabsLayer does, and snaps with Reduce Motion. */
    public get presence(): PresenceOptions {
        return {
            pose: { opacity: 0 },
            timing: { ...motion.hover, duration: Timed.reducesMotion() ? 0 : motion.hover.duration },
        };
    }

    // #endregion

    // #region Constructors

    /** Takes ownership of the interface's held shortcut while this panel is mounted. */
    public constructor(window: RecentTabPanelProps) {
        this.window = window;
        this.commitsWhenListed = false;
        this.earlySteps = 0;
        this.pointer = null;
        this.items = $state.raw<readonly RecentTabItem[] | null>(null);
        this.index = $state(0);
        this.shown = $state(false);
        this.shownTabId = $derived(this.items?.[0]?.focusedTabId);
        this.tabsById = $derived(
            new Map(this.window.spaces.flatMap((space) => space.tabs.map((tab) => [tab.id, tab] as const))),
        );
        this.spacesById = $derived(new Map(this.window.spaces.map((space) => [space.id, space])));
        this.list = $derived(this.items ?? []);
        this.mixesSpaces = $derived(new Set(this.list.map((item) => item.spaceId)).size > 1);
        this.spokenTitles = $derived(this.list.map((item, index) => this.label(item, index)));
        this.widths = $derived(this.list.map((item) => this.cardWidth(item.tabIds.length)));
        this.naturalWidth = $derived(
            this.widths.reduce((sum, width) => sum + width, 0) +
                spacing.small * Math.max(this.widths.length - 1, 0) +
                spacing.large * 2,
        );
        this.scale = $derived(
            Math.min(
                1,
                Math.max(0, (innerWidth.current ?? globalThis.innerWidth) - spacing.large * 2) /
                    Math.max(this.naturalWidth, 1),
            ),
        );
        this.isOpen = $derived(this.shown && this.items !== null);
        this.hasCards = $derived(this.widths.length > 0);
        this.width = $derived(this.naturalWidth * this.scale);
        this.height = $derived(
            (DesignLayout.recentTabThumbnailHeight.points +
                DesignLayout.recentTabTitleHeight.points +
                spacing.small * 3 +
                spacing.large * 2) *
                this.scale,
        );
        this.scaleTransform = $derived(this.scale < 1 ? `scale(${this.scale})` : undefined);
        this.announcement = $derived(this.isOpen && !this.ended ? this.spoken(this.index) : "");
        $effect(() => {
            const width = this.widths[this.index] ?? this.cardWidth(1);
            this.highlightMotion.move(this.ring, this.offset(this.index), width / this.cardWidth(1));
        });
        $effect(() => {
            const register = this.window.register;
            untrack(() => register(this));
            return () => {
                if (!this.ended) register(null);
            };
        });
        $effect(() => this.poll());
        $effect(() => {
            const timer = setTimeout(() => (this.shown = true), 100);
            return () => clearTimeout(timer);
        });
        $effect(() => {
            const showing = this.shown;
            void this.shownTabId;
            untrack(() => this.pictureShownTabs(showing));
        });
    }

    // #endregion

    // #region Actions - Holding

    /** Selects the card and finishes the held shortcut. */
    public commitAt(index: number): void {
        this.index = index;
        this.finish(true);
    }

    /** Ends the hold and optionally shows the highlighted tab. */
    public finish(commits: boolean): void {
        if (this.ended) return;
        if (commits && !this.items) {
            this.commitsWhenListed = true;
            return;
        }
        this.ended = true;
        const item = commits && this.items && this.index > 0 ? this.items[this.index] : undefined;
        const { core, windowId } = this.window.session;
        if (item)
            void core.send(ShowTab({ windowId, spaceId: item.spaceId, tabId: item.focusedTabId })).catch(() => {});
        this.window.onEnd();
    }

    /** Moves one card in the direction the held shortcut pressed, wrapping around. */
    public step(by: 1 | -1): void {
        this.shown = true;
        if (!this.items) this.earlySteps += by;
        else this.highlight(this.index + by);
    }

    /** Handles the keys the window gives the switcher while it holds the shortcut. */
    public keyDown(event: KeyboardEvent): void {
        if (KeyboardKey.control.matches(event) || KeyboardKey.shift.matches(event) || KeyboardKey.alt.matches(event))
            return;
        const command = RecentTabKey.pressedBy(event);
        if (this.releasedUnheard(event)) {
            this.finish(command?.commitsOnRelease ?? true);
            return;
        }
        this.shown = true;
        if (command) {
            command.apply(this, event);
            return;
        }
        if (RecentTabPanel.digit.test(event.key) && Number(event.key) <= (this.items?.length ?? 0))
            this.highlight(Number(event.key) - 1);
    }

    /** Commits when a modifier that holds the panel is released. */
    public keyUp(event: KeyboardEvent): void {
        if (RecentTabHold.releases(event, this.window.start.hold)) this.finish(true);
    }

    /** Dismisses the switcher when the keyboard goes elsewhere. */
    public lostKeys(): void {
        this.finish(false);
    }

    private releasedUnheard(event: { ctrlKey: boolean; altKey: boolean }): boolean {
        const { control, alt } = this.window.start.hold;
        return (control && !event.ctrlKey) || (alt && !event.altKey);
    }

    private highlight(next: number): void {
        const count = this.items?.length ?? 0;
        if (count === 0) return;
        this.index = ((next % count) + count) % count;
    }

    // #endregion

    // #region Actions - Pointer

    /** Commits if the pointer says the held keys were released outside the panel. */
    public pointerMoved(event: PointerEvent): void {
        if (this.releasedUnheard(event)) this.finish(true);
    }

    /** An outside press dismisses the panel and goes no further. */
    public dismissFromPointer(event: PointerEvent): void {
        event.preventDefault();
        this.finish(false);
    }

    /** Tracks the card under the pointer once the pointer moves from its resting point. */
    public pointed(event: PointerEvent, index: number): void {
        const resting = this.pointer;
        if (!resting) {
            this.pointer = { x: event.clientX, y: event.clientY, moved: false };
            return;
        }
        if (!resting.moved) resting.moved = Math.hypot(event.clientX - resting.x, event.clientY - resting.y) > 1;
        if (resting.moved && index !== this.index) this.highlight(index);
    }

    // #endregion

    // #region Actions - Items

    private poll(): () => void {
        const { core, windowId } = this.window.session;
        let current = true;
        const ask = async (): Promise<void> => {
            try {
                const { items } = await core.query(RecentTabs({ windowId }));
                if (current && !this.ended) this.receive(items);
            } catch {
                // The next poll retries a failed query.
            }
        };
        void ask();
        const timer = setInterval(() => void ask(), 250);
        return () => {
            current = false;
            clearInterval(timer);
        };
    }

    private receive(items: readonly RecentTabItem[]): void {
        if (items.length === 0) {
            this.finish(false);
            return;
        }
        const start = this.window.start;
        const first = this.items === null;
        const index = first ? this.openingIndex(start, items.length) : this.retainedIndex(items);
        this.items = items;
        this.index = index;
        if (!first) return;
        if (start.lost) {
            this.finish(false);
            return;
        }
        if (start.released || this.commitsWhenListed) this.finish(true);
    }

    private openingIndex(start: SwitcherStart, count: number): number {
        const opening = start.direction > 0 ? Math.min(1, count - 1) : count - 1;
        const steps = start.steps + this.earlySteps;
        return (((opening + steps) % count) + count) % count;
    }

    private retainedIndex(items: readonly RecentTabItem[]): number {
        const highlighted = this.items?.[this.index];
        const kept = highlighted ? items.findIndex((item) => item.tabIds.includes(highlighted.focusedTabId)) : -1;
        return kept >= 0 ? kept : Math.min(this.index, items.length - 1);
    }

    private pictureShownTabs(showing: boolean): void {
        const item = this.items?.[0];
        if (!showing || !item) return;
        const { session, pictures } = this.window;
        for (const tabId of item.tabIds) {
            const pageId = this.window.pagesByTab.get(tabId);
            const page = pageId ? session.core.state.pages.get(pageId) : undefined;
            if (pageId && page?.live.url)
                pictures.capture(session.core, { pageId, tabId, address: page.live.url }, true);
        }
    }

    /** The ID the renderer uses to keep a card stable while the list refreshes. */
    public key(item: RecentTabItem): string {
        return `${item.spaceId}-${item.tabIds.join()}`;
    }

    /** Returns the tab that a card draws for this ID. */
    public tab(tabId: string): TabState | undefined {
        return this.tabsById.get(tabId);
    }

    /** Returns the live page of the tab, if any. */
    public page(tabId: string): string | null {
        return this.window.pagesByTab.get(tabId) ?? null;
    }

    /** Returns the Space badge for the last thumbnail when the list spans Spaces. */
    public badge(item: RecentTabItem, index: number): SpaceState | null {
        return this.mixesSpaces && index === item.tabIds.length - 1
            ? (this.spacesById.get(item.spaceId) ?? null)
            : null;
    }

    /** Whether assistive technologies should announce the card as current. */
    public isHighlighted(index: number): true | undefined {
        return index === this.index || undefined;
    }

    /** The card titles, Space if needed, and position, as read aloud. */
    public spoken(index: number): string {
        return this.spokenTitles[index] ?? "";
    }

    private label(item: RecentTabItem, index: number): string {
        const title = item.tabIds.map((tabId) => this.tab(tabId)?.displayTitle ?? "").join(", ");
        const space = this.mixesSpaces ? this.spacesById.get(item.spaceId)?.settings.name : undefined;
        const position = String(index + 1);
        const count = String(this.list.length);
        return space
            ? RecentTabPanel.text.format(RecentTabLabel.spacePosition, [title, space, position, count])
            : RecentTabPanel.text.format(RecentTabLabel.position, [title, position, count]);
    }

    private offset(index: number): number {
        const widths = this.widths;
        let offset = 0;
        for (let card = 0, count = Math.min(index, widths.length); card < count; card++)
            offset += (widths[card] ?? 0) + spacing.small;
        return offset;
    }

    /** The width of a page thumbnail in a single tab or split card. */
    public pageWidth(count: number): number {
        return count > 1 ? DesignLayout.recentTabSplitWidth.points : DesignLayout.recentTabSingleWidth.points;
    }

    private cardWidth(count: number): number {
        const pages = Math.max(count, 1);
        const { small } = spacing;
        return this.pageWidth(count) * pages + small * (pages - 1) + small * 2;
    }

    /** The tab accent behind its fallback thumbnail. */
    public thumbnailColor(tab: TabState): string | undefined {
        const accent = tab.iconAccent;
        return accent
            ? `rgb(${accent.red * 255} ${accent.green * 255} ${accent.blue * 255} / ${DesignOpacity.prominentStatusSurface.alpha})`
            : undefined;
    }

    // #endregion
}
