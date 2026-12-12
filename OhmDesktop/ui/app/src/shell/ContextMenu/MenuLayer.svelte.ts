import { tick, untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import { DesignMotion } from "@ohm/contracts";

import { MenuKey } from "./MenuKey";
import type { MenuLine } from "./MenuLine";
import { MenuPanel } from "./MenuPanel.svelte";

// #region Types

/** Where a menu opens, in the window's coordinates. */
export interface MenuPoint {
    readonly clientX: number;
    readonly clientY: number;
    /** Whether the menu ends at the point rather than starts there, as a pop-up button's menu meets the button's trailing edge. */
    readonly endsAtPoint?: boolean;
    /** The control or row whose menu this is, when it has a spoken name. */
    readonly label?: string;
}

// #endregion

/**
 * The window's menus, drawn in the interface on Ohm's flyout as the Mac's
 * menus wear the system's: one menu at a time, a panel where the person
 * asked for it, kept inside the window, with each submenu beside the row
 * that opens it. While a menu shows, a layer over the window takes every
 * press, so a press elsewhere only closes it, as Windows' own menus do, and
 * the menu takes the keyboard (`MenuKey`): arrows move through it and into
 * and out of submenus, a letter goes to the next row it starts, Enter
 * chooses and Escape closes the innermost panel. The menu goes when the
 * window stops being the one in use, or changes size, as a system menu
 * does. The window makes one layer where it is built and hands it to
 * whatever opens a menu in it.
 */
export class MenuLayer {
    // #region Variables

    /** Where the open menu was asked for, or null while none shows. */
    private origin = $state.raw<MenuPoint | null>(null);

    /** The open panels, the menu first and each submenu after the panel it opened from. */
    public panels = $state.raw<readonly MenuPanel[]>([]);

    /** Ends the wait of whoever presented the open menu. */
    private finished: (() => void) | null = null;
    private hoverTimer: ReturnType<typeof setTimeout> | undefined;
    public element: HTMLElement | undefined;
    private restoreFocus: HTMLElement | null = null;
    private opened = 0;

    /** Whether a menu shows, which keeps a floating sidebar out and the window's keys away. */
    public get isOpen(): boolean {
        return this.origin !== null;
    }

    /** What a root menu opened from; a submenu names its owning row. */
    public get label(): string {
        return this.origin?.label || this.restoreFocus?.getAttribute("aria-label") || "Context menu";
    }

    // #endregion

    // #region Constructors

    /** The layer of the window the component that makes it draws, which it follows for as long as that component stays. */
    public constructor() {
        $effect(() => this.listenWhileOpen());
    }

    // #endregion

    // #region Actions - Presenting

    /**
     * Shows `lines` as a menu at `point`, closing any menu that shows, and
     * answers once the menu has gone; a row the person chose does its work as
     * it goes. A menu with no rows shows nothing. `highlighted` is the row
     * the keys start on, as a pop-up button's menu starts on its chosen
     * option, or none.
     */
    public present(point: MenuPoint, lines: readonly MenuLine[], highlighted = -1): Promise<void> {
        if (lines.length === 0) return Promise.resolve();
        this.finish(null);
        this.restoreFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null;
        this.origin = point;
        const menu = new MenuPanel(this, ++this.opened, lines, 0, null, false);
        menu.highlighted = highlighted;
        this.panels = [menu];
        return new Promise((done) => {
            this.finished = done;
        });
    }

    /** Ends the menu, with the row the person chose, which then does its work, or with nothing. */
    public finish(chosen: MenuLine | null): void {
        clearTimeout(this.hoverTimer);
        const finished = this.finished;
        this.finished = null;
        this.origin = null;
        this.panels = [];
        this.restoreFocus?.focus({ preventScroll: true });
        this.restoreFocus = null;
        finished?.();
        chosen?.perform();
    }

    /** Waits until the dismissed menu has faded from the window. */
    public async waitForDismissal(): Promise<void> {
        await tick();
        if (this.isOpen || !this.element?.isConnected) return;
        const departing = Array.from(this.element.children);
        if (departing.length === 0) return;
        // Svelte keeps the panels in the DOM until their outros finish.
        await new Promise<void>((resolve) => {
            const removal = new MutationObserver(() => {
                if (departing.some((panel) => panel.isConnected)) return;
                removal.disconnect();
                resolve();
            });
            removal.observe(document.body, { childList: true, subtree: true });
        });
    }

    /** A press on the layer itself, outside every panel, closes the menu. */
    public pressOutside(event: PointerEvent): void {
        if (event.target === event.currentTarget) this.finish(null);
    }

    /** Where the layer stands: over Setup while it shows, as Setup lies over the window, else over the window. */
    public host(): Element {
        return document.querySelector(".setup-window") ?? document.querySelector(".browser-window") ?? document.body;
    }

    // #endregion

    // #region Actions - Panels

    /** The panel open beside `panel`, if any. */
    public panelAfter(panel: MenuPanel): MenuPanel | undefined {
        return this.panels[panel.depth + 1];
    }

    /**
     * Places `panel` inside the window once it is drawn. The panel takes the
     * focus, as it takes the keys. Both wait until the turn that mounts it has
     * finished, before the frame paints: by then the layer has moved into the
     * window, a move that would take the focus back, and the panel has its
     * size, so the menu's first frame shows it where it belongs.
     */
    public place(panel: MenuPanel): Attachment<HTMLDivElement> {
        return (element) =>
            untrack(() => {
                panel.element = element;
                const origin = this.origin;
                const parent = this.panels[panel.depth - 1] ?? null;
                queueMicrotask(() => {
                    if (
                        origin &&
                        this.panels[panel.depth] === panel &&
                        panel.element === element &&
                        element.isConnected
                    )
                        panel.arrange(origin, parent);
                });
                return () => {
                    if (panel.element === element) panel.element = null;
                };
            });
    }

    /** Opens `lines` beside row `index` of `panel`, or highlights into the submenu already open there. */
    public openSubmenu(panel: MenuPanel, index: number, lines: readonly MenuLine[], highlightsFirst: boolean): void {
        const open = this.panelAfter(panel);
        if (open?.from === index) {
            if (highlightsFirst) {
                open.element?.focus({ preventScroll: true });
                open.highlight(open.first());
            }
            return;
        }
        this.panels = [
            ...this.panels.slice(0, panel.depth + 1),
            new MenuPanel(this, ++this.opened, lines, panel.depth + 1, index, highlightsFirst),
        ];
    }

    /** Closes the submenus deeper than `panel`, which takes the focus back with its row still highlighted. */
    public closeDeeper(panel: MenuPanel): void {
        if (this.panels.length <= panel.depth + 1) return;
        this.panels = this.panels.slice(0, panel.depth + 1);
        panel.element?.focus({ preventScroll: true });
    }

    /** Closes the innermost submenu; the menu itself stays. */
    public stepOut(panel: MenuPanel): void {
        const parent = this.panels[panel.depth - 1];
        if (parent) this.closeDeeper(parent);
    }

    /** Closes the innermost submenu, or the menu when no submenu is open. */
    public dismiss(panel: MenuPanel): void {
        const parent = this.panels[panel.depth - 1];
        if (!parent) {
            this.finish(null);
            return;
        }
        this.closeDeeper(parent);
    }

    // #endregion

    // #region Actions - Pointer

    /** The pointer came onto row `index` of `panel`: it highlights, and once it rests, its submenu opens or another closes. */
    public hover(panel: MenuPanel, index: number, event: PointerEvent): void {
        clearTimeout(this.hoverTimer);
        if (this.panels[panel.depth] !== panel) return;
        const line = panel.lines[index];
        const open = this.panelAfter(panel);
        const aims = open?.from !== index && panel.aimsAt(open, event);
        const dwell = aims ? DesignMotion.submenuAimMilliseconds : DesignMotion.submenuRestMilliseconds;
        if (!aims) panel.highlighted = line.isChoosable ? index : -1;
        this.hoverTimer = setTimeout(() => {
            if (this.panels[panel.depth] !== panel) return;
            panel.highlighted = line.isChoosable ? index : -1;
            if (line.isChoosable) line.rest(panel, index);
            else this.closeDeeper(panel);
            panel.track(event);
        }, dwell);
    }

    /** The pointer left `panel`: the innermost panel lets its highlight go. */
    public leave(panel: MenuPanel): void {
        clearTimeout(this.hoverTimer);
        if (this.panels.length === panel.depth + 1) panel.highlighted = -1;
    }

    /** The person chose row `index` of `panel`, by a click or the keys. */
    public choose(panel: MenuPanel, index: number): void {
        const line = panel.lines[index];
        if (line?.isChoosable) line.choose(panel, index);
    }

    // #endregion

    // #region Actions - Keys

    /** The menu takes every key while it shows; the innermost panel answers. */
    private press(event: KeyboardEvent): void {
        event.preventDefault();
        event.stopPropagation();
        // The keys take over from the pointer: a submenu waiting on its rest neither opens nor closes.
        clearTimeout(this.hoverTimer);
        const panel = this.panels.at(-1);
        if (!panel) return;
        const key = MenuKey.pressedBy(event);
        if (key) {
            key.perform(this, panel);
            return;
        }
        if (event.key.length !== 1 || event.ctrlKey || event.altKey || event.metaKey) return;
        const found = panel.startingWith(event.key.toLocaleLowerCase());
        if (found >= 0) panel.highlight(found);
    }

    /** While a menu shows, the window's keys are the menu's, and the window going or resizing closes it. */
    private listenWhileOpen(): (() => void) | undefined {
        if (!this.isOpen) return;
        const close = (): void => this.finish(null);
        const press = (event: KeyboardEvent): void => this.press(event);
        window.addEventListener("blur", close);
        window.addEventListener("resize", close);
        window.addEventListener("keydown", press, true);
        return () => {
            window.removeEventListener("blur", close);
            window.removeEventListener("resize", close);
            window.removeEventListener("keydown", press, true);
        };
    }

    // #endregion
}
