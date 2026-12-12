import type { Attachment } from "svelte/attachments";

import { SidebarChromeLabel } from "@ohm/contracts";

import { SpecialKey } from "../core/SpecialKey";

/** Receives the finished or cancelled Split View name. */
export interface SplitNameHost {
    finish(name: string | null): void;
}

/**
 * Drives the inline Split View rename field: focuses and selects its initial
 * value on mount, commits on Return or focus loss, and cancels on Escape.
 */
export class SplitNameFieldModel {
    // #region Variables

    private readonly host: SplitNameHost;
    private ended: boolean;

    /** The name the field opened with, preserved regardless of external updates while editing. */
    public readonly initialValue: string;

    /** The placeholder and accessible name for the rename field. */
    public get label(): string {
        return SidebarChromeLabel.splitViewName.text;
    }

    // #endregion

    // #region Constructors

    /** Creates an inline rename session starting from `initial`. */
    public constructor(initial: string, host: SplitNameHost) {
        this.initialValue = initial;
        this.host = host;
        this.ended = false;
    }

    // #endregion

    // #region Actions - Input

    /** Focuses and selects the input element once it mounts. */
    public focus(): Attachment<HTMLInputElement> {
        return (field) => {
            field.focus();
            field.select();
        };
    }

    /** Handles Return to commit and Escape to cancel, while keeping clicks and keys from the row. */
    public keyDown(event: KeyboardEvent & { currentTarget: HTMLInputElement }): void {
        event.stopPropagation();
        // A key that composes text, as an input method's Enter does, is the field's.
        if (event.isComposing || event.keyCode === 229) return;
        if (SpecialKey.returnKey.matches(event)) this.end(event.currentTarget.value);
        if (SpecialKey.escape.matches(event)) this.end(null);
    }

    /** Commits the current field value when focus leaves the input. */
    public focusOut(event: FocusEvent & { currentTarget: HTMLInputElement }): void {
        this.end(event.currentTarget.value);
    }

    private end(name: string | null): void {
        if (this.ended) return;
        this.ended = true;
        this.host.finish(name);
    }

    // #endregion
}
