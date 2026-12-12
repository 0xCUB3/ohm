import type { Attachment } from "svelte/attachments";

import { SpecialKey } from "../core/SpecialKey";

/** Focus entry and return for floating surfaces, with Tab containment for modal surfaces. */
export class SurfaceFocus {
    // #region Static Variables

    private static readonly candidates =
        "a[href], button, input, select, textarea, iframe, embed, [tabindex], [contenteditable]";
    private static readonly open: HTMLElement[] = [];
    private static readonly visible = "visible";

    // #endregion

    // #region Actions - Focus

    /** Whether this surface can answer Escape before another surface above it. */
    public static isFront(element: HTMLElement): boolean {
        return SurfaceFocus.open.at(-1) === element && !element.ownerDocument.querySelector('[role="menu"]:focus');
    }

    /** Holds focus for the mounted surface and returns it to the invoking control on dismissal. */
    public static hold(modal: boolean, initial?: string, invoker?: HTMLElement | null): Attachment<HTMLElement> {
        return (element) => {
            const host = element.ownerDocument;
            const previous = invoker ?? host.activeElement;
            SurfaceFocus.open.push(element);
            const focusInitial = (): void => {
                if (!element.isConnected || element.contains(host.activeElement)) return;
                const target = initial ? element.querySelector<HTMLElement>(initial) : null;
                (target ?? element).focus({ preventScroll: true });
                if (target instanceof HTMLInputElement && target.hasAttribute("data-autofocus")) target.select();
            };
            const contain = (event: FocusEvent): void => {
                if (!SurfaceFocus.isFront(element) || !(event.target instanceof Element)) return;
                if (!element.contains(event.target) && !event.target.closest('[role="menu"]')) focusInitial();
            };
            const cycle = (event: KeyboardEvent): void => {
                if (event.defaultPrevented || !SpecialKey.tab.matches(event) || !SurfaceFocus.isFront(element)) return;
                const items = [...element.querySelectorAll<HTMLElement>(SurfaceFocus.candidates)].filter(
                    (item) =>
                        item.tabIndex >= 0 &&
                        !item.matches(":disabled") &&
                        !item.closest("[inert], [aria-hidden=true]") &&
                        item.getClientRects().length > 0 &&
                        getComputedStyle(item).visibility === SurfaceFocus.visible,
                );
                const index = items.indexOf(host.activeElement as HTMLElement);
                if (index >= 0 && (event.shiftKey ? index > 0 : index < items.length - 1)) return;
                event.preventDefault();
                const next = event.shiftKey ? items.at(-1) : items[0];
                (next ?? element).focus({ preventScroll: true });
            };
            if (modal) {
                host.addEventListener("focusin", contain);
                element.addEventListener("keydown", cycle);
            }
            queueMicrotask(() => {
                if (SurfaceFocus.isFront(element)) focusInitial();
            });
            return () => {
                const index = SurfaceFocus.open.indexOf(element);
                SurfaceFocus.open.splice(index, 1);
                host.removeEventListener("focusin", contain);
                element.removeEventListener("keydown", cycle);
                if (!(previous instanceof HTMLElement) || index !== SurfaceFocus.open.length) return;
                queueMicrotask(() => {
                    const active = host.activeElement;
                    if (previous.isConnected && (active === host.body || element.contains(active)))
                        previous.focus({ preventScroll: true });
                });
            };
        };
    }

    // #endregion
}
