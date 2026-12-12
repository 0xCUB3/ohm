import type { Attachment } from "svelte/attachments";

import { SpecialKey } from "../../core/SpecialKey";

/** Receives the committed or cancelled inline title edit. */
export interface RenameFieldHost {
    finish(title: string | null): void;
}

/**
 * Drives an inline sidebar title rename field: focuses on mount, selects its
 * initial text on focus, commits on Return or focus loss, and cancels on Escape.
 */
export class RenameFieldModel {
    // #region Variables

    private readonly host: RenameFieldHost;
    private ended: boolean;

    /** The draft title currently edited in the field. */
    public draft: string;

    // #endregion

    // #region Constructors

    /** Creates an inline rename field seeded with `initial`. */
    public constructor(initial: string, host: RenameFieldHost) {
        this.host = host;
        this.ended = false;
        this.draft = $state(initial);
    }

    // #endregion

    // #region Actions - Input

    /** Focuses the input element as soon as it mounts. */
    public focus(): Attachment<HTMLInputElement> {
        return (field) => field.focus();
    }

    /** Commits on Return and cancels on Escape unless an IME is composing. */
    public keyDown(event: KeyboardEvent): void {
        // A key that finishes composing a character belongs to the input method.
        if (event.isComposing) return;
        if (SpecialKey.returnKey.matches(event)) {
            this.end(this.draft);
            return;
        }
        if (SpecialKey.escape.matches(event)) this.end(null);
    }

    /** Commits the current draft when focus leaves the field. */
    public focusOut(): void {
        this.end(this.draft);
    }

    private end(title: string | null): void {
        if (this.ended) return;
        this.ended = true;
        this.host.finish(title);
    }

    // #endregion
}
