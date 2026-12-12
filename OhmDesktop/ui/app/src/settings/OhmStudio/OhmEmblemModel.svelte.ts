import { untrack } from "svelte";

import {
    ArtworkEditorLabel,
    type OhmCharge,
    OhmChargeKind,
    type OhmChargeKindVisitor,
    OhmMonogramStyle,
    OhmStudioStep,
    OhmSymbol,
    type SpaceOhm,
    visitOhmChargeKind,
} from "@ohm/contracts";

import type { Choice } from "../controls";
import type { SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";
import { OhmEmblemSource } from "./OhmEmblemSource.svelte";
import { OhmHeraldicEmblemSource } from "./OhmHeraldicEmblemSource";
import type { OhmStudioModel } from "./OhmStudioModel.svelte";

// #region Types

type LetterInput = Event & { currentTarget: HTMLInputElement };

interface EmblemEmojiPopover {
    readonly step: OhmStudioStep;
    readonly anchor: DOMRect;
}

// #endregion

/** BrowserOhmStudioEmblem's active source, remembered source fields, and search and arrangement controls. */
export class OhmEmblemModel implements OhmChargeKindVisitor<OhmEmblemSource> {
    // #region Static Variables

    private static readonly firstEmblems = 12;
    private static readonly selectableSymbols = OhmSymbol.all.filter((symbol) => symbol.isOffered);

    /** The heraldic tile's ohm size. */
    public static readonly ohmSize = 52;
    /** The sources the core offers, in its order. */
    public static readonly sources = OhmChargeKind.all.map((kind) => ({ value: kind.name, label: kind.title }));
    /** The letter styles the core offers, in its order. */
    public static readonly letterStyles = OhmMonogramStyle.all.map((style) => ({ value: style, label: style.title }));

    // #endregion

    // #region Variables

    private readonly editor: SpaceAppearanceModel;
    private readonly heraldicSource: OhmEmblemSource;
    private readonly systemSource: OhmEmblemSource;
    private readonly emojiSource: OhmEmblemSource;
    private readonly monogramSource: OhmEmblemSource;
    private readonly noSource: OhmEmblemSource;
    private source: OhmEmblemSource;
    private showsAll: boolean;
    private picksEmoji: EmblemEmojiPopover | null;
    private readonly words: string;
    private readonly matching: readonly OhmSymbol[];
    private readonly charge: OhmCharge;
    private readonly key: string;

    /** Studio's core-supplied tile previews and allowed arrangements. */
    public readonly studio: OhmStudioModel;
    /** The search field's current value. */
    public search: string;
    /** The heraldic tiles currently visible. */
    public readonly shown: readonly OhmSymbol[];
    /** The arrangement menu's current choices. */
    public readonly arrangements: readonly Choice<string>[];
    /** Where to show the emoji picker, when open. */
    public readonly emojiPopovers: readonly EmblemEmojiPopover[];

    /** The source menu's selected value. */
    public get sourceName(): string {
        return this.source.kind.name;
    }

    /** Whether the heraldic gallery is showing. */
    public get showsHeraldry(): boolean {
        return this.source === this.heraldicSource;
    }

    /** Whether the inline symbol picker is showing. */
    public get showsSymbols(): boolean {
        return this.source === this.systemSource;
    }

    /** Whether the emoji button is showing. */
    public get showsEmoji(): boolean {
        return this.source === this.emojiSource;
    }

    /** Whether the monogram fields are showing. */
    public get showsMonogram(): boolean {
        return this.source === this.monogramSource;
    }

    /** Whether the arrangement row is showing. */
    public get showsArrangement(): boolean {
        return this.source !== this.noSource;
    }

    /** Whether the gallery has any results. */
    public get hasEmblems(): boolean {
        return this.shown.length > 0;
    }

    /** Whether the unfiltered gallery can expand and collapse. */
    public get canExpand(): boolean {
        return !this.words && this.matching.length > OhmEmblemModel.firstEmblems;
    }

    /** The gallery expansion button's title. */
    public get expansionTitle(): string {
        return this.showsAll
            ? ArtworkEditorLabel.showFewerEmblems.text
            : ArtworkEditorLabel.browseAllEmblems.text.replace("%lld", String(this.matching.length));
    }

    /** Whether the current charge differs from the default charge. */
    public get canResetSource(): boolean {
        return this.key !== this.chargeKey(this.studio.defaultCharge);
    }

    /** Whether the current arrangement differs from the default arrangement. */
    public get canResetArrangement(): boolean {
        return this.ohm.chargeLayout.name !== this.editor.defaults.ohm.chargeLayout.name;
    }

    /** The menu value for the current arrangement. */
    public get arrangement(): string {
        return this.ohm.chargeLayout.name;
    }

    /** The system symbol worn by the ohm, when the current charge has one. */
    public get systemSymbol(): string {
        return this.sourceOf(this.charge) === this.systemSource ? (this.charge.text ?? "") : "";
    }

    /** The emoji last picked in its source. */
    public get emojiText(): string {
        return this.emojiSource.text ?? "";
    }

    /** The letters last entered, including while the field is empty. */
    public get letters(): string {
        return this.monogramSource.text ?? "";
    }

    /** The current monogram style. */
    public get letterStyle(): OhmMonogramStyle {
        return this.monogramSource.style ?? OhmMonogramStyle.serif;
    }

    private get ohm(): SpaceOhm {
        return this.editor.look.ohm;
    }

    // #endregion

    // #region Constructors

    /** Edits the ohm in the Space editor that opened Studio. */
    public constructor(editor: SpaceAppearanceModel, studio: OhmStudioModel) {
        this.editor = editor;
        this.studio = studio;
        this.heraldicSource = new OhmHeraldicEmblemSource(editor);
        this.systemSource = new OhmEmblemSource(OhmChargeKind.system, { text: "sparkles", style: null });
        this.emojiSource = new OhmEmblemSource(OhmChargeKind.emoji, { text: "🦁", style: null });
        this.monogramSource = new OhmEmblemSource(OhmChargeKind.monogram, {
            text: "C",
            style: OhmMonogramStyle.serif,
        });
        this.noSource = new OhmEmblemSource(OhmChargeKind.none, { text: null, style: null });
        this.charge = $derived(studio.charge);
        this.source = $state.raw(untrack(() => this.sourceOf(this.charge)));
        this.search = $state("");
        this.showsAll = $state(false);
        this.picksEmoji = $state.raw(null);
        this.words = $derived(this.search.trim().toLowerCase());
        this.matching = $derived(this.matchingEmblems());
        this.shown = $derived(
            this.words || this.showsAll ? this.matching : this.matching.slice(0, OhmEmblemModel.firstEmblems),
        );
        this.key = $derived(this.chargeKey(this.charge));
        this.arrangements = $derived(
            studio.arrangements.map((layout) => ({ value: layout.name, label: layout.title })),
        );
        this.emojiPopovers = $derived(this.picksEmoji ? [this.picksEmoji] : []);
        $effect(() => this.followCharge(this.key));
    }

    // #endregion

    // #region Actions - Sources

    /** The draft fields for the heraldic source. */
    public heraldic(): OhmEmblemSource {
        return this.heraldicSource;
    }

    /** The draft fields for the system symbol source. */
    public system(): OhmEmblemSource {
        return this.systemSource;
    }

    /** The draft fields for the emoji source. */
    public emoji(): OhmEmblemSource {
        return this.emojiSource;
    }

    /** The draft fields for the monogram source. */
    public monogram(): OhmEmblemSource {
        return this.monogramSource;
    }

    /** The charge that wears no emblem. */
    public none(): OhmEmblemSource {
        return this.noSource;
    }

    /** Selects and writes the source named in the menu. */
    public chooseSource(name: string): void {
        const kind = OhmChargeKind.named(name) ?? OhmChargeKind.none;
        this.source = visitOhmChargeKind(kind, this);
        this.writeCharge(this.source);
    }

    /** Restores the default ohm's symbol and charge together. */
    public resetSource(): void {
        const defaults = this.editor.defaults.ohm;
        this.write({ ...this.ohm, symbol: defaults.symbol, charge: defaults.charge });
    }

    private sourceOf(charge: OhmCharge): OhmEmblemSource {
        return visitOhmChargeKind(charge.kind, this);
    }

    private followCharge(_key: string): void {
        untrack(() => {
            const charge = this.charge;
            const source = this.sourceOf(charge);
            if (source === this.noSource) return;
            this.source = source;
            source.restore(charge);
        });
    }

    private chargeKey(charge: OhmCharge): string {
        return `${charge.kind.name}|${charge.symbol?.name ?? ""}|${charge.text ?? ""}|${charge.style?.name ?? ""}`;
    }

    // #endregion

    // #region Actions - Gallery

    /** Whether the ohm wears this heraldic tile. */
    public wears(symbol: OhmSymbol): boolean {
        return this.sourceOf(this.charge) === this.heraldicSource && this.charge.symbol?.name === symbol.name;
    }

    /** Gives the ohm a heraldic emblem. */
    public pickHeraldic(symbol: OhmSymbol): void {
        this.write({ ...this.ohm, symbol, charge: null });
    }

    /** Toggles between the compact and expanded heraldic gallery. */
    public toggleGallery(): void {
        this.showsAll = !this.showsAll;
    }

    private matchingEmblems(): readonly OhmSymbol[] {
        const words = this.words;
        return words
            ? OhmEmblemModel.selectableSymbols.filter((symbol) => symbol.title.toLowerCase().includes(words))
            : OhmEmblemModel.selectableSymbols;
    }

    // #endregion

    // #region Actions - Artwork

    /** Gives the ohm the system symbol picked inline. */
    public pickSymbol(name: string): void {
        this.systemSource.text = name;
        this.writeCharge(this.systemSource);
    }

    /** Opens the emoji picker at its button. */
    public openEmoji(event: MouseEvent & { currentTarget: HTMLButtonElement }): void {
        this.picksEmoji = { step: OhmStudioStep.emblem, anchor: event.currentTarget.getBoundingClientRect() };
    }

    /** Closes the emoji picker. */
    public closeEmoji(): void {
        this.picksEmoji = null;
    }

    /** Gives the ohm the chosen emoji and closes the picker. */
    public pickEmoji(emoji: string): void {
        this.emojiSource.text = emoji;
        this.writeCharge(this.emojiSource);
        this.closeEmoji();
    }

    /** Remembers a monogram edit and writes it when it contains letters. */
    public typeLetters(event: LetterInput): void {
        const text = event.currentTarget.value;
        this.monogramSource.text = text;
        if (text.trim()) this.writeCharge(this.monogramSource);
    }

    /** Changes the monogram's letter style. */
    public chooseStyle(style: OhmMonogramStyle): void {
        this.monogramSource.style = style;
        this.writeCharge(this.monogramSource);
    }

    // #endregion

    // #region Actions - Arrangement

    /** Writes the core layout named in the arrangement menu, if offered. */
    public chooseArrangement(name: string): void {
        const chargeLayout = this.studio.arrangements.find((layout) => layout.name === name);
        if (chargeLayout) this.write({ ...this.ohm, chargeLayout });
    }

    /** Restores the default charge layout. */
    public resetArrangement(): void {
        this.write({ ...this.ohm, chargeLayout: this.editor.defaults.ohm.chargeLayout });
    }

    private writeCharge(source: OhmEmblemSource): void {
        this.write({ ...this.ohm, charge: source.charge() });
    }

    private write(ohm: SpaceOhm): void {
        this.editor.write({ ...this.editor.look, ohm, hasCustomAppearance: true });
    }

    // #endregion
}
