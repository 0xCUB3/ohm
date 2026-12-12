import type { Attachment } from "svelte/attachments";

/**
 * An element moved into another while it shows, as React's `createPortal`
 * did, for a surface that must stand over everything the window draws:
 * `<div {@attach Portal.to()}>`.
 *
 * The element stands alone in a container of its own there (`display:
 * contents`, so it lays out as the target's child). Svelte removes a block by
 * walking its nodes from the first to the last, so an element moved among
 * the target's own children would walk it into theirs. An element that opens
 * a block must also close it: in-place siblings after it in the same block
 * would be left behind, so give it a block, or a wrapper, of its own.
 */
export class Portal {
    // #region Variables

    private readonly target: () => Element | null;

    // #endregion

    // #region Constructors

    private constructor(target: () => Element | null) {
        this.target = target;
    }

    // #endregion

    // #region Actions - Attaching

    /** The attachment that moves its element into the element `target` reads when it attaches, the page by default. */
    public static to(target: () => Element | null = (): Element => document.body): Attachment {
        const portal = new Portal(target);
        return (node) => portal.attach(node);
    }

    /** Moves `node` into the target, answering what puts it back out, or nothing when there is no target yet. */
    private attach(node: Element): (() => void) | undefined {
        const destination = this.target();
        if (!destination) return;
        const container = document.createElement("div");
        container.style.display = "contents";
        destination.appendChild(container);
        container.appendChild(node);
        return (): void => {
            node.remove();
            container.remove();
        };
    }

    // #endregion
}
