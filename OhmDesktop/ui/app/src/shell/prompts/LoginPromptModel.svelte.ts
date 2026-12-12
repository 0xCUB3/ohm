import { entranceScale, motion, spacing } from "@ohm/design";

import type { PresenceOptions } from "../../animation/MotionTypes";
import { SpecialKey } from "../../core/SpecialKey";
import type { LoginPrompts, PageLoginPrompt } from "./LoginPrompts.svelte";

// #region Types

interface LoginPromptPosition {
    readonly left?: number;
    readonly top?: number;
    readonly above: boolean;
    readonly visible: boolean;
}

// #endregion

/** Places BrowserCredentialChrome's save and field prompts inside the page card. */
export class LoginPromptModel {
    // #region Variables

    private readonly prompts: LoginPrompts;
    private readonly source: { readonly current: PageLoginPrompt };
    private size = $state.raw({ width: 0, height: 0, cardWidth: 0, cardHeight: 0 });
    private panel: HTMLElement | null = null;

    public readonly offer = $derived.by(() => this.source.current.offer);
    public readonly anchored = $derived(this.offer.field !== null);
    public readonly symbol = $derived(this.symbolForOffer());
    public readonly showsCardSettings = $derived(this.anchored && this.offer.isCard === true);
    public readonly cardSettingsTitle = "Payment Cards…";
    public readonly showsPasswordSettings = $derived.by(
        () => this.anchored && !this.offer.isAddress && !this.offer.isCard && this.prompts.offersSettings,
    );
    public readonly position = $derived(this.place());
    public readonly entrance = $derived<PresenceOptions>({
        pose: this.anchored
            ? { opacity: 0, scale: entranceScale }
            : { opacity: 0, y: -(this.size.height || spacing.large) },
        origin: this.position.above ? "bottom left" : "top left",
        timing: motion.floatingPane,
    });

    // #endregion

    // #region Constructors

    public constructor(prompts: LoginPrompts, source: { readonly current: PageLoginPrompt }) {
        this.prompts = prompts;
        this.source = source;
    }

    // #endregion

    // #region Actions - Placement

    /** Sets up measurement and keyboard ownership for one prompt. */
    public mount(): (panel: HTMLElement) => () => void {
        return (panel) => {
            this.panel = panel;
            const card = panel.parentElement;
            const previous = document.activeElement;
            const observer = new ResizeObserver(() => this.measure());
            observer.observe(panel);
            if (card) observer.observe(card);
            this.measure();
            const outside = (event: PointerEvent): void => this.outside(event);
            document.addEventListener("pointerdown", outside, true);
            return () => {
                observer.disconnect();
                document.removeEventListener("pointerdown", outside, true);
                this.panel = null;
                if (panel.contains(document.activeElement) && previous instanceof HTMLElement)
                    previous.focus({ preventScroll: true });
            };
        };
    }

    private outside(event: PointerEvent): void {
        if (event.target instanceof Node && this.panel?.contains(event.target)) return;
        this.dismiss();
    }

    private measure(): void {
        const { panel } = this;
        const card = panel?.parentElement;
        if (!panel || !card) return;
        this.size = {
            width: panel.offsetWidth,
            height: panel.offsetHeight,
            cardWidth: card.clientWidth,
            cardHeight: card.clientHeight,
        };
    }

    private place(): LoginPromptPosition {
        const { field } = this.offer;
        if (!field) return { above: false, visible: true };
        const { zoom } = this.source.current;
        const { width, height, cardWidth, cardHeight } = this.size;
        const inset = spacing.large;
        const gap = spacing.small;
        const x = field.x * zoom;
        const y = field.y * zoom;
        const bottom = y + field.height * zoom;
        const visible =
            !!width && !!height && bottom > 0 && y < cardHeight && x < cardWidth && x + field.width * zoom > 0;
        const above = bottom + gap + height + inset > cardHeight && y - gap - height >= inset;
        return {
            left: Math.max(inset, Math.min(x, cardWidth - width - inset)),
            top: Math.max(inset, Math.min(above ? y - gap - height : bottom + gap, cardHeight - height - inset)),
            above,
            visible,
        };
    }

    // #endregion

    // #region Actions - Choice

    private symbolForOffer(): string {
        if (this.offer.isCard) return "creditcard";
        return this.offer.isAddress ? "house.fill" : "key";
    }

    public choose(handle: string): void {
        this.prompts.choose(handle);
    }

    public chooseNotNow(): void {
        if (this.offer.notNow) this.choose(this.offer.notNow.handle);
    }

    public chooseNever(): void {
        if (this.offer.never) this.choose(this.offer.never.handle);
    }

    public highlights(handle: string): boolean {
        return this.anchored && this.prompts.selectedHandle === handle;
    }

    public dismiss(): void {
        this.prompts.dismiss();
    }

    public press(event: KeyboardEvent): void {
        if (!this.panel || event.isComposing) return;
        if (SpecialKey.escape.matches(event)) {
            event.preventDefault();
            this.dismiss();
            return;
        }
        if (!this.panel.contains(document.activeElement)) return;
        const step = SpecialKey.downArrow.matches(event) ? 1 : SpecialKey.upArrow.matches(event) ? -1 : 0;
        if (!step) return;
        const buttons = Array.from(this.panel.querySelectorAll("button"));
        const index = buttons.findIndex((button) => button === document.activeElement);
        buttons[(index + step + buttons.length) % buttons.length]?.focus();
        event.preventDefault();
    }

    // #endregion
}
