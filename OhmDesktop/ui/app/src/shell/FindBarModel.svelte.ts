import { FindLabel, formatFindLabelTextWithCounts } from "@ohm/contracts";

import { SpecialKey } from "../core/SpecialKey";
import type { PageFindSession } from "./PageFindSession.svelte";
import { ShownPage } from "./ShownPage";

/**
 * Coordinates the floating Find-in-Page bar: focuses and selects its query
 * field on presentation/request, routes Return/Shift+Return/Escape, formats
 * match counts, and returns keyboard focus to the page on dismiss.
 */
export class FindBarModel {
    // #region Variables

    private readonly readSession: () => PageFindSession;

    /** The mounted query `<input>` element. */
    public field = $state<HTMLInputElement | undefined>(undefined);

    /** The current per-page find session. */
    public get session(): PageFindSession {
        return this.readSession();
    }

    /** Whether the find bar is currently presented. */
    public get presented(): boolean {
        return this.session.presented;
    }

    /** Whether a non-empty query is entered. */
    public get hasQuery(): boolean {
        return this.session.query.length > 0;
    }

    /** The formatted visible match count (e.g. "2 of 5"), or null when no count is shown. */
    public get matchPosition(): string | null {
        const count = this.session.reading.count;
        return count ? formatFindLabelTextWithCounts(FindLabel.matchPosition, count.ordinal, count.total) : null;
    }

    /** The spoken match count for assistive technologies, or undefined when no count is shown. */
    public get matchPositionSpoken(): string | undefined {
        const count = this.session.reading.count;
        return count
            ? formatFindLabelTextWithCounts(FindLabel.matchPositionSpoken, count.ordinal, count.total)
            : undefined;
    }

    /** The fallback status label when no match count is shown. */
    public get statusLabel(): string | null {
        return this.session.reading.status.label;
    }

    /** Whether the fallback status reads as a no-match failure. */
    public get readsAsFailure(): boolean {
        return this.session.reading.status.readsAsFailure;
    }

    /** The test id attribute for the fallback status span. */
    public get statusTestId(): string | undefined {
        return this.statusLabel === null ? undefined : "find-result";
    }

    // #endregion

    // #region Constructors

    /** Creates the find bar model and wires query-field focus/selection. */
    public constructor(readSession: () => PageFindSession) {
        this.readSession = readSession;

        $effect(() => {
            const input = this.field;
            const session = this.session;
            const asked = session.presented && session.focusesQueryField;
            void session.focusRequest;
            if (!asked) return;
            input?.focus();
            input?.select();
        });
    }

    // #endregion

    // #region Actions - Search

    /** Dismisses the find bar and restores keyboard focus to the shown page. */
    public close(): void {
        this.session.dismiss();
        requestAnimationFrame(ShownPage.focus);
    }

    /** Searches when typed text differs from the current query. */
    public onInput(event: Event & { currentTarget: HTMLInputElement }): void {
        const value = event.currentTarget.value;
        if (value !== this.session.query) this.session.search(value);
    }

    /** Searches for the previous match. */
    public previous(): void {
        this.session.search(this.session.query, true);
    }

    /** Searches for the next match. */
    public next(): void {
        this.session.search(this.session.query);
    }

    /** Handles Escape to close and Return/Shift+Return to step matches. */
    public keyDown(event: KeyboardEvent): void {
        // A key that composes text, as an input method's Enter does, is the field's.
        if (event.isComposing) return;
        if (event.keyCode === SpecialKey.escape.code) {
            event.preventDefault();
            this.close();
            return;
        }
        if (
            event.keyCode === SpecialKey.returnKey.code &&
            event.target === this.field &&
            !event.ctrlKey &&
            !event.altKey &&
            !event.metaKey
        ) {
            event.preventDefault();
            this.session.search(this.session.query, event.shiftKey);
        }
    }

    // #endregion
}
