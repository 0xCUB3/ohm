import type { Attachment } from "svelte/attachments";

import { motion, spacing } from "@ohm/design";

import type { PresenceOptions } from "../../../animation/MotionTypes";
import { Timed } from "../../../animation/Timed";
import { SpecialKey } from "../../../core/SpecialKey";
import { SurfaceFocus } from "../../SurfaceFocus";

// #region Types

/** What a sheet's buttons and Escape do, as the view that shows it passes them. */
export interface SheetActions {
    readonly onPrimary: () => void;
    readonly onSecondary: (() => void) | undefined;
    readonly onEscape: () => void;
}

// #endregion

/**
 * A dialog sheet's behaviour, as the Mac's alert sheet holds the keyboard
 * (`Sheet.svelte`): it takes the focus as it appears, on its field marked to
 * take it, its text selected, or else on its primary button, and gives it
 * back once it goes unless something else has taken it since; Enter answers
 * with the primary button, Escape as `onEscape` says, and Tab goes round the
 * sheet's own controls; and it follows whether its title or message wraps,
 * which turns them to read from the leading edge, as a longer alert does.
 */
export class SheetModel {
    // #region Static Variables

    /** The system sheet's descent, approximated using Ohm's floating pane motion. */
    public static get presence(): PresenceOptions {
        return {
            pose: { opacity: 0, y: -spacing.medium },
            timing: Timed.reducesMotion() ? motion.hover : motion.floatingPane,
        };
    }

    public static readonly backdrop: PresenceOptions = { pose: { opacity: 0 }, timing: motion.hover };

    // #endregion

    // #region Variables

    private readonly actions: SheetActions;

    /** Whether the title or message runs over more than one line. */
    public wraps = $state(false);

    // #endregion

    // #region Constructors

    /** The sheet whose buttons and Escape do what `actions` says. */
    public constructor(actions: SheetActions) {
        this.actions = actions;
    }

    // #endregion

    // #region Actions - Focus

    /** Holds the keyboard in the sheet's form while it shows. */
    public hold(focusSecondary: boolean, invoker?: HTMLElement): Attachment<HTMLFormElement> {
        const initial = focusSecondary ? "button[type=button]" : "[data-autofocus], button[type=submit]";
        return SurfaceFocus.hold(true, initial, invoker);
    }

    // #endregion

    // #region Actions - Answers

    /** The primary button, or Enter in a field, answers. */
    public submit(event: SubmitEvent): void {
        event.preventDefault();
        this.actions.onPrimary();
    }

    /** The second button answers as `onSecondary` says, or else as Escape does. */
    public second(): void {
        (this.actions.onSecondary ?? this.actions.onEscape)();
    }

    /** Escape answers as `onEscape` says, and Tab goes round the sheet's own controls. */
    public press(event: KeyboardEvent): void {
        if (event.defaultPrevented || !SpecialKey.escape.matches(event)) return;
        event.preventDefault();
        event.stopPropagation();
        this.actions.onEscape();
    }

    // #endregion

    // #region Actions - Layout

    /** Follows whether the words in `body` wrap while it shows. */
    public measure(): Attachment<HTMLElement> {
        return (body) => {
            const observer = new ResizeObserver(() => {
                this.wraps = [...body.querySelectorAll(".sheet-title, .sheet-message")].some(
                    (line) => SheetModel.lines(line) > 1,
                );
            });
            observer.observe(body);
            return () => observer.disconnect();
        };
    }

    private static lines(line: Element): number {
        const height = parseFloat(getComputedStyle(line).lineHeight) || 16;
        return Math.round(line.getBoundingClientRect().height / height);
    }

    // #endregion
}
