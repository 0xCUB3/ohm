import type { Attachment } from "svelte/attachments";

import { ShortcutSpecialKey } from "@ohm/contracts";

import { SpecialKey } from "../core/SpecialKey";

/** Keeps one keyboard entry point in a tree, tile grid or horizontal strip. */
export class RovingFocus {
    // #region Static Variables

    public static readonly tree = new RovingFocus('[role="treeitem"]', true, true, undefined, true);
    public static readonly pins = new RovingFocus('[role="option"]', false, false, "--pin-columns", true);
    public static readonly spaces = new RovingFocus('[role="tab"]');
    public static readonly toolbar = new RovingFocus("button");
    public static readonly settings = new RovingFocus(".settings-nav-row", true);
    public static readonly swatches = new RovingFocus('[role="radio"]', false, false, "--swatch-columns");
    private static readonly menuKey = "ContextMenu";
    private static readonly f10 = SpecialKey.named(ShortcutSpecialKey.f10.name);

    // #endregion

    // #region Variables

    private readonly selector: string;
    private readonly vertical: boolean;
    private readonly hierarchical: boolean;
    private readonly columns: string | undefined;
    private readonly recoversRemovedFocus: boolean;

    // #endregion

    // #region Constructors

    private constructor(
        selector: string,
        vertical = false,
        hierarchical = false,
        columns?: string,
        recoversRemovedFocus = false,
    ) {
        this.selector = selector;
        this.vertical = vertical;
        this.hierarchical = hierarchical;
        this.columns = columns;
        this.recoversRemovedFocus = recoversRemovedFocus;
    }

    // #endregion

    // #region Actions - Focus

    /** Mounts arrow and boundary navigation, including when the core replaces items in the collection. */
    public attach(): Attachment<HTMLElement> {
        return (container) => {
            let current: HTMLElement | undefined;
            let focusedItem: HTMLElement | null = null;
            let previousItems: readonly HTMLElement[] = [];
            const refresh = (): void => {
                const items = this.items(container);
                const removed = focusedItem && !focusedItem.isConnected ? previousItems.indexOf(focusedItem) : -1;
                const active = document.activeElement;
                const recovers =
                    this.recoversRemovedFocus &&
                    removed >= 0 &&
                    (active === document.body || active instanceof HTMLEmbedElement);
                previousItems = items;
                if (recovers) {
                    focusedItem = null;
                    current = items[Math.min(removed, items.length - 1)];
                }
                if (!current || !items.includes(current))
                    current =
                        items.find((item) =>
                            item.matches(
                                '[aria-current="page"], [aria-current="true"], [aria-selected="true"], [aria-checked="true"]',
                            ),
                        ) ?? items[0];
                for (const item of items) {
                    item.setAttribute("data-roving-item", "");
                    item.tabIndex = item === current ? 0 : -1;
                    for (const action of item.querySelectorAll<HTMLElement>("[data-roving-action]"))
                        action.tabIndex = item === current ? 0 : -1;
                }
                if (recovers) this.reach(current ?? container.closest("aside") ?? undefined);
            };
            const focused = (event: FocusEvent): void => {
                if (!(event.target instanceof HTMLElement)) return;
                const item = event.target.closest<HTMLElement>(this.selector);
                if (!item || !container.contains(item)) return;
                focusedItem = item;
                current = item;
                refresh();
            };
            const blurred = (event: FocusEvent): void => {
                if (event.relatedTarget instanceof Node && container.contains(event.relatedTarget)) return;
                const item = focusedItem;
                queueMicrotask(() => {
                    if (focusedItem === item && item?.isConnected && !item.contains(document.activeElement))
                        focusedItem = null;
                });
            };
            const keydown = (event: KeyboardEvent): void => {
                if (event.defaultPrevented || event.ctrlKey || event.altKey || event.metaKey) return;
                const from = event.target;
                if (!(from instanceof HTMLElement) || !from.matches(this.selector)) return;
                if (event.key === RovingFocus.menuKey || (event.shiftKey && RovingFocus.f10?.matches(event))) {
                    const point = from.getBoundingClientRect();
                    const opened = !from.dispatchEvent(
                        new MouseEvent("contextmenu", {
                            bubbles: true,
                            cancelable: true,
                            button: 2,
                            clientX: point.left,
                            clientY: point.bottom,
                        }),
                    );
                    if (opened) event.preventDefault();
                    return;
                }
                if (event.shiftKey) return;
                const items = this.items(container);
                const index = items.indexOf(from);
                if (index < 0) return;
                const key = SpecialKey.pressedBy(event);
                if (this.hierarchical && (key === SpecialKey.leftArrow || key === SpecialKey.rightArrow)) {
                    event.preventDefault();
                    this.disclose(from, items, key === SpecialKey.rightArrow);
                    return;
                }
                const next = this.destination(container, key, index, items.length);
                if (next === undefined) return;
                event.preventDefault();
                this.reach(items[next]);
            };
            const changes = new MutationObserver(refresh);
            changes.observe(container, {
                childList: true,
                subtree: true,
                attributes: true,
                attributeFilter: ["disabled", "aria-selected", "aria-current", "aria-checked"],
            });
            container.addEventListener("focusin", focused);
            if (this.recoversRemovedFocus) container.addEventListener("focusout", blurred);
            container.addEventListener("keydown", keydown);
            refresh();
            return () => {
                changes.disconnect();
                container.removeEventListener("focusin", focused);
                container.removeEventListener("focusout", blurred);
                container.removeEventListener("keydown", keydown);
            };
        };
    }

    private items(container: HTMLElement): HTMLElement[] {
        return [...container.querySelectorAll<HTMLElement>(this.selector)].filter(
            (item) => !item.matches(":disabled") && item.getClientRects().length > 0,
        );
    }

    private destination(
        container: HTMLElement,
        key: SpecialKey | undefined,
        index: number,
        size: number,
    ): number | undefined {
        if (key === SpecialKey.home) return 0;
        if (key === SpecialKey.end) return size - 1;
        const columns = this.columns ? Number(getComputedStyle(container).getPropertyValue(this.columns)) || 1 : 1;
        const back = key === SpecialKey.leftArrow || key === SpecialKey.upArrow;
        const across = !this.vertical && (key === SpecialKey.leftArrow || key === SpecialKey.rightArrow);
        const down = (this.vertical || this.columns) && (key === SpecialKey.upArrow || key === SpecialKey.downArrow);
        if (!across && !down) return undefined;
        const step = down ? columns : 1;
        return Math.min(size - 1, Math.max(0, index + (back ? -step : step)));
    }

    private disclose(from: HTMLElement, items: readonly HTMLElement[], expands: boolean): void {
        const expanded = from.getAttribute("aria-expanded");
        if (expanded === String(!expands)) {
            from.click();
            return;
        }
        if (expands) {
            const owned = from.getAttribute("aria-owns");
            const group = owned ? from.ownerDocument.getElementById(owned) : null;
            this.reach(items.find((item) => group?.contains(item)));
            return;
        }
        const group = from.closest<HTMLElement>("[data-branch]");
        if (group) this.reach(items.find((item) => item.getAttribute("aria-owns") === group.id));
    }

    private reach(element: HTMLElement | undefined): void {
        element?.focus({ preventScroll: true });
        element?.scrollIntoView({ block: "nearest", inline: "nearest" });
    }

    // #endregion
}
