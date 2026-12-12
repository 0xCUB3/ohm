import { untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

/**
 * The Space whose page in Settings is asked to edit its name, as the Mac's
 * Rename begins editing it in place: the page's name field takes the focus,
 * its name selected, as soon as it shows that Space.
 */
export class SpaceRename {
    // #region Variables

    private pending = $state<string | null>(null);

    // #endregion

    // #region Actions - Renaming

    /** Asks the page of `spaceId` to edit its name. */
    public request(spaceId: string): void {
        this.pending = spaceId;
    }

    /** Attaches to the name field of `spaceId`'s page, which takes the focus when its Space's rename is asked. */
    public field(spaceId: string): Attachment<HTMLInputElement> {
        return (element) => {
            if (this.pending !== spaceId) return;
            untrack(() => {
                this.pending = null;
            });
            requestAnimationFrame(() => {
                element.focus();
                element.select();
            });
        };
    }

    // #endregion
}
