import { untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import { PointerPress } from "../../core/PointerPress";
import { SpecialKey } from "../../core/SpecialKey";
import { ExtensionStore } from "../../ExtensionStore";
import type { Session } from "../../Session";
import type { QuestionButton } from "../questions/QuestionButton";
import { SurfaceFocus } from "../SurfaceFocus";
import type { ExtensionInstallReview } from "./ExtensionInstallReview";
import { WindowPrompts } from "./WindowPrompts.svelte";

/**
 * The window's install review as it shows, as the Mac's
 * `BrowserChromeWebStoreInstallView` presents one: the review the core lists
 * first, drawn whole once the core has described it; the actions arm after
 * each stage has shown, so a gesture meant for another stage does not
 * answer it; the access shown, and
 * the Spaces for copies hidden, until the person turns them; the download's
 * progress as the engine reports it; Escape pressing the button that answers
 * it; and, once the review leaves the window's queue however it ends, the
 * window's extension store let go of it, which restates the listing's button.
 */
export class ExtensionReviewModel {
    // #region Static Variables

    /** The delay Windows uses to arm a review after a stage appears. */
    private static readonly armingDelay = 500;

    // #endregion

    // #region Variables

    private readonly session: Session;
    /** The install whose review the window showed last, which the store is let go of once it leaves. */
    private shownInstall: string | null;
    /** The armed stage and the earliest timestamp of a gesture it accepts. */
    private armed = $state.raw<{ key: string; since: number } | null>(null);
    /** The press held on a button of the current stage. */
    private readonly gesture = new PointerPress();
    private downloaded = $state<number | null>(null);
    private artwork = $state.raw<string | null>(null);

    /** Whether the access the package asks for is shown. */
    public accessOpen = $state(true);

    /** Whether the Spaces a copy may go to are shown. */
    public copiesOpen = $state(false);

    /** The review the window shows now, or null. */
    public get review(): ExtensionInstallReview | null {
        return WindowPrompts.of(this.session)?.review ?? null;
    }

    /** The package's own artwork as an address while its consent shows, or null where it has none. */
    public get icon(): string | null {
        return this.artwork;
    }

    /** How much of the package has arrived, from 0 through 1, while it downloads, or null. */
    public get progress(): number | null {
        const review = this.review;
        return review?.isPreparing ? this.downloaded : null;
    }

    // #endregion

    // #region Constructors

    /** The review shown in the window open over `session`. */
    public constructor(session: Session) {
        this.session = session;
        this.shownInstall = null;
        $effect(() => this.arm(this.review?.stageKey ?? null));
        $effect(() => this.draw(this.review?.consent?.promptId ?? null));
        $effect(() => this.follow(this.review?.key ?? null));
        $effect(() => ExtensionStore.shared.subscribe(() => this.readProgress()));
    }

    // #endregion

    // #region Actions - Answering

    /** Whether the review's current stage takes an answer now. */
    public accepts(review: ExtensionInstallReview): boolean {
        return (
            this.armed?.key === review.stageKey &&
            this.review?.stageKey === review.stageKey &&
            !WindowPrompts.of(this.session)?.isAnswering(review.actionId)
        );
    }

    /** Starts a press only if it began on the armed stage. */
    public beginPress(event: PointerEvent, review: ExtensionInstallReview): void {
        if (!this.armedFor(event, review)) return;
        this.gesture.begin(event);
        this.focusReview(event.currentTarget);
        event.preventDefault();
    }

    /** Answers after the same press releases over its original button. */
    public finishPress(event: PointerEvent, review: ExtensionInstallReview, button: QuestionButton): void {
        if (this.gesture.end(event)) this.press(review, button, event.currentTarget);
    }

    /** Return or Space answers with the focused button once the stage is armed. */
    public pressFocused(event: KeyboardEvent, review: ExtensionInstallReview, button: QuestionButton): void {
        if ((SpecialKey.returnKey.matches(event) || SpecialKey.space.matches(event)) && this.freshKey(event, review))
            this.press(review, button, event.currentTarget);
    }

    /** Takes an assistive activation on a button of the armed stage. */
    public activate(event: MouseEvent, review: ExtensionInstallReview, button: QuestionButton): void {
        if (event.detail === 0 && this.armedFor(event, review)) this.press(review, button, event.currentTarget);
    }

    /** Return and Escape press the buttons marked for them on this review. */
    public keyDown(event: KeyboardEvent, review: ExtensionInstallReview): void {
        const escapes = SpecialKey.escape.matches(event);
        if (!escapes && !SpecialKey.returnKey.matches(event)) return;
        if (!this.freshKey(event, review)) return;
        const button = review.buttons.find((candidate) => (escapes ? candidate.answersEscape : candidate.isDefault));
        if (button) this.press(review, button, event.currentTarget);
    }

    /** Consumes the key and checks that it began once the stage was armed. */
    private freshKey(event: KeyboardEvent, review: ExtensionInstallReview): boolean {
        if (event.isComposing) return false;
        event.preventDefault();
        event.stopPropagation();
        return !event.repeat && this.armedFor(event, review);
    }

    /** Uses the event's timestamp in case a busy frame delayed its delivery. */
    private armedFor(event: Event, review: ExtensionInstallReview): boolean {
        return this.accepts(review) && event.timeStamp >= (this.armed?.since ?? Number.POSITIVE_INFINITY);
    }

    /** Keeps the keyboard on the review when the selected button disappears. */
    private press(review: ExtensionInstallReview, button: QuestionButton, source: EventTarget | null): void {
        if (!this.accepts(review)) return;
        this.focusReview(source);
        button.press();
    }

    /** The dialog keeps focus across changes to its actions. */
    private focusReview(source: EventTarget | null): void {
        if (source instanceof HTMLElement)
            source.closest<HTMLElement>(".extension-review")?.focus({ preventScroll: true });
    }

    // #endregion

    // #region Actions - Presentation

    /** Turns the access the package asks for into view or out of it. */
    public toggleAccess(): void {
        this.accessOpen = !this.accessOpen;
    }

    /** Turns the Spaces a copy may go to into view or out of it. */
    public toggleCopies(): void {
        this.copiesOpen = !this.copiesOpen;
    }

    /** The review takes the keyboard as it comes, never on Add Extension, so Escape reaches it. */
    public hold(): Attachment<HTMLElement> {
        return SurfaceFocus.hold(true);
    }

    // #endregion

    // #region Actions - Following

    /** Arms this presentation once its stage has had time to show. */
    private arm(key: string | null): (() => void) | undefined {
        this.armed = null;
        if (!key) return undefined;
        const timer = setTimeout(
            () => (this.armed = { key, since: performance.now() }),
            ExtensionReviewModel.armingDelay,
        );
        return () => {
            clearTimeout(timer);
            this.gesture.cancel();
        };
    }

    /** Holds the artwork of the consent `promptId` names as an address for as long as that consent shows. */
    private draw(promptId: string | null): (() => void) | undefined {
        const bytes = untrack(() => this.review?.consent?.surface.icon ?? null);
        if (!promptId || !bytes?.length) return undefined;
        const address = URL.createObjectURL(new Blob([bytes as BlobPart], { type: "image/png" }));
        this.artwork = address;
        return () => {
            this.artwork = null;
            URL.revokeObjectURL(address);
        };
    }

    /** A review that left the window's queue lets the store go of its install. */
    private follow(installId: string | null): void {
        untrack(() => {
            const shown = this.shownInstall;
            this.shownInstall = installId;
            if (shown === null || shown === installId) return;
            this.accessOpen = true;
            this.copiesOpen = false;
            ExtensionStore.shared.reviewEnded(this.session, shown);
        });
    }

    /** Takes the engine's report of how much of the shown install's package has arrived. */
    private readProgress(): void {
        const review = ExtensionStore.shared.review;
        this.downloaded = review && review.installId === this.shownInstall ? review.downloaded : null;
    }

    // #endregion
}
