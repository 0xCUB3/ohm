import type { Intent } from "@ohm/contracts";

import type { Session } from "../Session";
import { RadioNavigation } from "./controls/RadioNavigation";

// #region Types

/** One card of an Appearance choice: its title, whether it is chosen, what its window draws, and the intent it sends. */
export interface AppearanceCard {
    readonly title: string;
    readonly isChosen: boolean;
    /** Whether the card's window carries the address bar along its page's top, rather than in its sidebar. */
    readonly showsBarAbovePage: boolean;
    /** Whether the card's window draws its Space switcher as dots, rather than icons. */
    readonly showsDots: boolean;
    readonly choosing: Intent;
}

// #endregion

/**
 * An Appearance choice drawn as one window preview for each option, the
 * chosen one marked, as the Mac's `OhmPreviewButton` rows on Settings ›
 * Appearance: the cards, whether each draws its window cropped to the
 * sidebar's foot where the Space switcher sits, and the keys that move
 * among them. Each choice the core leaves to the platform is a subclass that
 * says what its cards are. The sample a preview window shows is Windows' own
 * art, as the Mac's previews draw a sample Space of their own.
 */
export abstract class AppearanceCards {
    // #region Static Variables

    /** The sample tabs a preview window lists, each with its emoji. */
    public static readonly sampleTabs: readonly (readonly [string, string])[] = [
        ["🗂️", "Monday overview"],
        ["📄", "Launch notes"],
        ["🧠", "Decision log"],
        ["✅", "Launch checklist"],
    ];

    /** The window buttons, the navigation strip, the address field, the pins and the Space a preview window draws. */
    public static readonly sample = {
        caption: "● ● ●",
        navigation: "‹　›　⟳",
        address: "⌕　Search or enter website",
        pins: "🌐　　 📐　　 📅　　 📁",
        space: "♜　Personal",
        dots: "●　●　●　●",
    } as const;

    // #endregion

    // #region Variables

    protected readonly session: Session;

    /** The sample tabs each card lists: all of them, or those the crop leaves in view. */
    public get tabs(): readonly (readonly [string, string])[] {
        return this.cropsToSwitcher ? AppearanceCards.sampleTabs.slice(1) : AppearanceCards.sampleTabs;
    }

    // #endregion

    // #region Constructors

    protected constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Abstract Methods

    /** Whether each card crops its window to the sidebar's foot, where the Space switcher sits. */
    public abstract readonly cropsToSwitcher: boolean;

    /** The cards, in the order of the choice's options. */
    public abstract get cards(): readonly AppearanceCard[];

    // #endregion

    // #region Actions - Choosing

    /** Chooses `card`'s option. */
    public choose(card: AppearanceCard): void {
        void this.session.core.send(card.choosing).catch(() => undefined);
    }

    /** Whether the card at `index` takes Tab, which the chosen card does, or the first while none is. */
    public takesTab(index: number): boolean {
        const chosen = this.cards.findIndex((card) => card.isChosen);
        return index === chosen || (chosen < 0 && index === 0);
    }

    /** The arrow keys on the card at `index`, which choose and focus the next or previous card, as a radio group's do. */
    public keys(index: number): (event: KeyboardEvent & { currentTarget: HTMLElement }) => void {
        const choices = this.cards.map((card) => ({ value: card }));
        return RadioNavigation.handler(choices, index, (card) => this.choose(card));
    }

    // #endregion
}
