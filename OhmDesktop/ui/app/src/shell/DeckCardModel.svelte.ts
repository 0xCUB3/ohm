import { untrack } from "svelte";

import { motion as tokens } from "@ohm/design";

import { SpringAnimation } from "../animation/SpringAnimation";
import { Timed } from "../animation/Timed";

/** Reactive inputs describing one card in a Split View header's stacked deck. */
export interface DeckCardSource {
    readonly focused: boolean;
    readonly focusedId: string | null;
    readonly size: number;
    readonly style: { readonly x: number; readonly y: number; readonly scale: number; readonly rotate: number };
}

/**
 * Animates a Split View deck icon's focus hop (up a fifth of its size and back)
 * and moves it through the deck as BrowserSidebarSplitGroupThumbnail does.
 */
export class DeckCardModel {
    // #region Static Variables

    private static readonly hopTiming = { duration: tokens.collection.visualDuration, ease: "easeInOut" } as const;
    private static readonly hopShare = 0.18;

    // #endregion

    // #region Variables

    private readonly source: DeckCardSource;
    private first: boolean;

    /** The inner face element that hops when this card receives focus. */
    public face: HTMLSpanElement | null;

    // #endregion

    // #region Constructors

    /** Creates the focus-hop model for one stacked deck icon. */
    public constructor(source: DeckCardSource) {
        this.source = source;
        this.first = true;
        this.face = null;

        $effect(() => this.hopOnFocus());
    }

    // #endregion

    // #region Actions - Animation

    /** Retargets the card's deck position while its face can hop independently. */
    public attach(element: HTMLElement): void {
        const spring = new SpringAnimation(element);
        let last: readonly number[] | undefined;
        $effect(() => {
            const { x, y, scale, rotate } = this.source.style;
            void Timed.reducesMotion();
            const current = spring.sample();
            const pose = [x, y, scale, rotate];
            element.style.transform = DeckCardModel.transform(pose);
            spring.play(
                tokens.collection,
                current?.pose ?? last ?? pose,
                pose,
                (value) => ({
                    transform: DeckCardModel.transform(value),
                }),
                current?.velocity,
            );
            last = pose;
        });
        $effect(() => () => spring.cancel());
    }

    private static transform([x, y, scale, rotate]: readonly number[]): string {
        return `translate(${x}px, ${y}px) scale(${scale}) rotate(${rotate}deg)`;
    }

    private hopOnFocus(): void {
        void this.source.focusedId;
        const focused = this.source.focused;
        untrack(() => {
            if (this.first) {
                this.first = false;
                return;
            }
            if (!focused || Timed.reducesMotion() || !this.face) return;
            const { duration, css } = Timed.of(DeckCardModel.hopTiming);
            this.face.animate(
                [
                    { transform: "translateY(0px)", easing: css },
                    { transform: `translateY(${-this.source.size * DeckCardModel.hopShare}px)`, easing: css },
                    { transform: "translateY(0px)" },
                ],
                { duration },
            );
        });
    }

    // #endregion
}
