import { untrack } from "svelte";

import { type HouseTilePaint, type SpaceHouse, type SpaceHouseStyle, SpaceIconStyle } from "@ohm/contracts";

import { EmojiIcon } from "../../appearance/EmojiIcon";
import type { Choice } from "../controls";
import type { LookEditor } from "./LookEditor.svelte";
import { SpaceOhmIconOption } from "./SpaceOhmIconOption";
import { SpaceEmojiIconOption } from "./SpaceEmojiIconOption";
import type { SpaceIconArtwork, SpaceIconOption } from "./SpaceIconOption";
import { SpaceSymbolIconOption } from "./SpaceSymbolIconOption";

// #region Types

/** The Space editor and its current symbol. */
export interface SpaceIconPickerProps {
    readonly editor: LookEditor;
    readonly identity: { wear(symbol: string): void };
    readonly symbol: string;
}

interface ArtworkPopover {
    readonly anchor: DOMRect;
    readonly option: SpaceIconOption;
}

// #endregion

/** BrowserSpaceIconPicker's artwork choice, starter gallery and anchored symbol and emoji pickers. */
export class SpaceIconPickerModel {
    // #region Static Variables

    private static readonly ohmOption = new SpaceOhmIconOption();
    private static readonly symbolOption = new SpaceSymbolIconOption();
    private static readonly emojiOption = new SpaceEmojiIconOption();

    /** The available choices in tab order. */
    public static readonly choices: readonly Choice<SpaceIconOption>[] = [
        SpaceIconPickerModel.ohmOption,
        SpaceIconPickerModel.symbolOption,
        SpaceIconPickerModel.emojiOption,
    ].map((value) => ({ value, label: value.label }));

    // #endregion

    // #region Variables

    private readonly props: SpaceIconPickerProps;
    private override: SpaceIconOption | null;
    private picking: ArtworkPopover | null;
    private readonly iconStyle: SpaceIconStyle;
    private readonly worn: SpaceIconOption;

    /** The button the open picker is anchored to. */
    public button: HTMLButtonElement | undefined;
    /** The emoji the Space wears, if it wears one. */
    public readonly emoji: string | null;
    /** The tab shown, which can run ahead of the Space while choosing its first emoji. */
    public readonly current: SpaceIconOption;
    /** The current choice's artwork button, when it has one. */
    public readonly artwork: SpaceIconArtwork | null;
    /** Popover anchors for the emoji picker, keyed by its presence. */
    public readonly emojiPopovers: readonly ArtworkPopover[];
    /** Popover anchors for the symbol picker, keyed by its presence. */
    public readonly symbolPopovers: readonly ArtworkPopover[];

    /** The Space's current icon symbol. */
    public get symbol(): string {
        return this.props.symbol;
    }

    /** The plain symbol shown as chosen in the picker, if any. */
    public get currentSymbol(): string {
        return this.emoji ? "" : this.symbol;
    }

    // #endregion

    // #region Constructors

    /** Follows the Space editor, owning only the picker state. */
    public constructor(props: SpaceIconPickerProps) {
        this.props = props;
        this.button = $state<HTMLButtonElement>();
        this.override = $state.raw(null);
        this.picking = $state.raw(null);
        this.emoji = $derived(EmojiIcon.emojiOf(this.symbol));
        this.iconStyle = $derived(this.props.editor.look.iconStyle);
        this.worn = $derived(
            this.iconStyle === SpaceIconStyle.layeredOhm
                ? SpaceIconPickerModel.ohmOption
                : this.emoji
                  ? SpaceIconPickerModel.emojiOption
                  : SpaceIconPickerModel.symbolOption,
        );
        this.current = $derived(this.override ?? this.worn);
        this.artwork = $derived(this.current.artwork(this));
        this.emojiPopovers = $derived.by(() => (this.picking?.option.choosesEmoji ? [this.picking] : []));
        this.symbolPopovers = $derived.by(() =>
            this.picking && !this.picking.option.choosesEmoji ? [this.picking] : [],
        );
        $effect(() => this.followIdentity(this.iconStyle, this.symbol));
    }

    // #endregion

    // #region Actions - Houses

    /** The core's gallery tiles for one style. */
    public houses(style: SpaceHouseStyle): readonly HouseTilePaint[] {
        return this.props.editor.tiles.houses.filter((tile) => tile.house.style === style);
    }

    /** Whether the core says the look wears this house. */
    public wears(house: SpaceHouse): boolean {
        return this.props.editor.choices?.wornHouse === house;
    }

    /** Applies the starter house the person selected. */
    public apply(house: SpaceHouse): void {
        void this.props.editor.applyHouse(house);
    }

    // #endregion

    // #region Actions - Artwork

    /** Selects the Space's ohm. */
    public wearOhm(): void {
        this.props.editor.wearOhm();
    }

    /** Keeps the current plain symbol, or starts with sparkles in place of an emoji. */
    public wearSymbol(): void {
        this.props.identity.wear(this.emoji ? "sparkles" : this.symbol);
    }

    /** Shows the emoji tab and opens its picker once the button has appeared. */
    public beginEmoji(): void {
        this.override = SpaceIconPickerModel.emojiOption;
        requestAnimationFrame(() => this.open(SpaceIconPickerModel.emojiOption));
    }

    /** Opens the current choice's picker at its artwork button. */
    public openCurrent(): void {
        this.open(this.current);
    }

    /** Gives the Space the symbol selected in the picker. */
    public chooseSymbol(name: string): void {
        this.props.identity.wear(name);
        this.close();
    }

    /** Gives the Space the emoji selected in the picker. */
    public chooseEmoji(emoji: string): void {
        this.chooseSymbol(`ohm.emoji:${emoji}`);
    }

    /** Closes the open picker. */
    public close(): void {
        this.picking = null;
    }

    private open(option: SpaceIconOption): void {
        const anchor = this.button?.getBoundingClientRect();
        if (anchor) this.picking = { option, anchor };
    }

    private followIdentity(_style: SpaceIconStyle, _symbol: string): void {
        untrack(() => (this.override = null));
    }

    // #endregion
}
