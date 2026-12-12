import { untrack } from "svelte";
import { SvelteMap } from "svelte/reactivity";

import type { ColumnEntry } from "./ColumnEntry";

// #region Types

/** The desktop engine supports atomic moves before the app's DOM types do. */
type ColumnParent = HTMLElement & { moveBefore?(element: Element, next: Element): void };

// #endregion

/** Places the Svelte-owned children of a page row in reading order without detaching their pages. */
export class ColumnPlacement {
    // #region Variables

    private readonly elements = new SvelteMap<string, Element>();

    /** Svelte keeps each entry's own mount point inside this marker. */
    public anchor = $state<HTMLDivElement | undefined>(undefined);

    // #endregion

    // #region Actions - Layout

    /** Registers an entry for its Svelte lifetime, including any exit transition. */
    public attach(element: Element): (() => void) | undefined {
        const key = element.getAttribute("data-column-entry");
        if (key === null) return;
        untrack(() => this.elements.set(key, element));
        return () => {
            this.elements.delete(key);
            element.remove();
        };
    }

    /** Places the entries once the current Svelte blocks are mounted, before FLIP measures their destinations. */
    public place(entries: readonly ColumnEntry[]): boolean {
        const anchor = this.anchor;
        const row: ColumnParent | null | undefined = anchor?.parentElement;
        if (!anchor || !row) return false;

        const elements: Element[] = [];
        for (const entry of entries) {
            const element = this.elements.get(entry.key);
            if (!element) return false;
            elements.push(element);
        }
        let next: Element = anchor;
        for (const element of elements.toReversed()) {
            if (element.parentElement !== row || element.nextElementSibling !== next) {
                if (row.moveBefore && element.isConnected === row.isConnected) row.moveBefore(element, next);
                else row.insertBefore(element, next);
            }
            next = element;
        }
        return true;
    }

    // #endregion
}
