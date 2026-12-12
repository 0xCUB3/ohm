import { on } from "svelte/events";

import { ShortcutModifiers } from "@ohm/contracts";

import { SpecialKey } from "../../core/SpecialKey";
import type { CompletionInsertion } from "../CompletionEditing";
import type { PaletteField, PaletteInteraction } from "../PaletteInteraction.svelte";
import { PaletteOfferViews } from "./PaletteOfferViews";

/** Sends native field edits and commands, as BrowserPlatformCommandPaletteField does on the Mac. */
export class PaletteInput implements PaletteField {
    // #region Variables

    private readonly model: PaletteInteraction;
    private readonly embedded: boolean;
    private readonly offers = new PaletteOfferViews(null);
    private native: HTMLInputElement | null;
    private composing: boolean;
    private focused: boolean;
    private initializedFocus: boolean;
    private selection: readonly [number, number] | null;

    /** Where the mirrored text ends, in the field's coordinates. */
    public left = $state(0);

    // #endregion

    // #region Constructors

    /** Connects the model that owns the field and its presentation. */
    public constructor(model: PaletteInteraction, embedded: boolean) {
        this.model = model;
        this.embedded = embedded;
        this.native = null;
        this.composing = false;
        this.focused = false;
        this.initializedFocus = false;
        this.selection = null;
    }

    // #endregion

    // #region Actions - Native editing

    /** Attaches a native editor and gives it the model's text. */
    public attach(element: HTMLInputElement): () => void {
        this.native = element;
        this.model.attach(this);
        element.value = this.model.text;
        const changed = (): void => this.selectionMoved();
        document.addEventListener("selectionchange", changed);
        // A tab change can blur the field while Svelte is removing its DOM.
        const stopBlur = on(element, "blur", () => this.model.rejectCompletion());
        return () => {
            stopBlur();
            document.removeEventListener("selectionchange", changed);
            this.model.attach(null);
            this.native = null;
            this.focused = false;
            this.initializedFocus = false;
        };
    }

    /** Selects the opening text and focuses when the field takes the keyboard. */
    public focus(allowed: boolean): void {
        const element = this.native;
        if (allowed && !this.focused && element) {
            element.focus();
            if (!this.initializedFocus) element.select();
        }
        if (element) this.initializedFocus = true;
        this.focused = allowed;
        this.report();
    }

    /** Reports the value and the browser's UTF-16 range. */
    public report(): void {
        const element = this.native;
        if (!element) return;
        const start = element.selectionStart ?? 0;
        const end = element.selectionEnd ?? 0;
        this.selection = [start, end];
        this.model.update(element.value, start, end, this.composing);
    }

    /** Reports a change of the selection while the input owns it. */
    public selectionMoved(): void {
        const element = this.native;
        if (!element || document.activeElement !== element) return;
        if (
            this.selection &&
            this.selection[0] === element.selectionStart &&
            this.selection[1] === element.selectionEnd
        )
            return;
        this.report();
    }

    /** Keeps composition local until its committed edit arrives. */
    public compose(active: boolean): void {
        this.composing = active;
        this.report();
    }

    /** Applies the core's accepted spelling using the range the editor chose. */
    public applyCompletion(edit: CompletionInsertion): void {
        this.native?.setRangeText(edit.text, edit.start, edit.end, "end");
        this.report();
    }

    /** Replaces the native text when entering or leaving a narrowing. */
    public replaceText(text: string): void {
        const element = this.native;
        if (!element) return;
        element.value = text;
        element.focus();
        element.setSelectionRange(text.length, text.length);
        this.report();
    }

    /** Measures the suffix's position in the field's own font. */
    public locateSuffix(mirror: HTMLSpanElement | undefined): void {
        const element = this.native;
        if (!element || !mirror) return;
        mirror.textContent = element.value;
        this.left = mirror.offsetWidth - element.scrollLeft;
    }

    // #endregion

    // #region Actions - Keys

    /** Routes the field's native commands, leaving ordinary editing to the browser. */
    public keydown(event: KeyboardEvent): void {
        if (this.composing || event.isComposing) return;
        const key = SpecialKey.pressedBy(event);
        if (key && this.press(key, event)) event.preventDefault();
        this.selectionMoved();
    }

    private press(key: SpecialKey, event: KeyboardEvent): boolean {
        if (key === SpecialKey.tab) {
            if (event.shiftKey || (this.model.hasCurrentFrame && !this.offers.present(this.model.tab))) return false;
            this.model.pressTab();
            return true;
        }
        if (key === SpecialKey.rightArrow || key === SpecialKey.end) return this.model.acceptCompletion();
        if (key === SpecialKey.downArrow) {
            if (event.altKey) this.model.step(1, true);
            else this.model.pressDown();
            return true;
        }
        if (key === SpecialKey.upArrow) {
            this.model.step(-1, event.altKey);
            return true;
        }
        if (key === SpecialKey.returnKey) {
            const mask =
                (event.ctrlKey ? ShortcutModifiers.Command : ShortcutModifiers.None) |
                (event.shiftKey ? ShortcutModifiers.Shift : ShortcutModifiers.None) |
                (event.altKey ? ShortcutModifiers.Option : ShortcutModifiers.None) |
                (event.metaKey ? ShortcutModifiers.Control : ShortcutModifiers.None);
            this.model.pressReturn(mask);
            return true;
        }
        if (key === SpecialKey.delete || key === SpecialKey.forwardDelete) {
            if (event.shiftKey && this.model.forget()) return true;
            return (
                key === SpecialKey.delete &&
                this.native?.value.length === 0 &&
                this.native.selectionStart === 0 &&
                this.model.leaveScope()
            );
        }
        if (key === SpecialKey.escape) {
            if (this.model.leaveScope()) return true;
            if (this.model.completion) {
                this.model.rejectCompletion();
                return true;
            }
            if (this.embedded) return false;
            this.model.dismiss();
            return true;
        }
        return false;
    }

    // #endregion
}
