import { untrack } from "svelte";

import {
    BannerPatternEdit,
    type OhmCharge,
    type OhmFinishChoice,
    OhmFinishEdit,
    OhmLayer,
    type OhmStudioStep,
    EditSpaceLook,
    FollowSpaceColorsEdit,
    type LookChoices,
    SetSpaceBranding,
    SetSpaceIdentity,
    ShuffleEdit,
    SpaceBannerPattern,
    type SpaceBranding,
    type SpaceOhm,
    SpaceIconStyle,
    type SpaceLookEdit,
    type SpacePaint,
    type SpaceState,
    SpaceWell,
} from "@ohm/contracts";

import type { PreparedAnswer } from "../../core/PreparedAnswer";
import type { Session } from "../../Session";
import { OhmStudioModel } from "../OhmStudio/OhmStudioModel.svelte";
import { OhmLayerFill } from "./OhmLayerFill";
import type { EditedFill } from "./EditedFill";
import { LookEditor } from "./LookEditor.svelte";
import { PacedSend } from "./PacedSend.svelte";
import { PatternTile } from "./PatternTile.svelte";
import { SpaceWellFill } from "./SpaceWellFill";

// #region Types

/** A look and what drawing it needs. */
export interface PaintedLook {
    readonly look: SpaceBranding;
    readonly paint: SpacePaint;
}

/** The fill whose color popover is open, under the swatch that opened it. */
export interface OpenedWell {
    readonly fill: EditedFill;
    readonly anchor: DOMRect;
    readonly element: HTMLElement;
}

/** A change to the look's own settings, such as its strength or fade, made as a whole look. */
export type LookSettings = Partial<
    Pick<
        SpaceBranding,
        "bannerStrength" | "readabilityFade" | "folderColorIntensity" | "textureStrength" | "textColorMode"
    >
>;

// #endregion

/**
 * A Space's Appearance page, as the Mac's BrowserOhmForge edits its look:
 * every color edit is a `SpaceLookEdit` the core makes for the Space
 * (`EditSpaceLook`), and the page draws the look and paint the core
 * publishes with the Space. A drag (a color popover's whole session, or a
 * slider's) hands the core its newest value at most once a frame, never more
 * than one at a time, and is one step to undo; a slider's own values show at
 * once while it moves. Undo is this page's history of the looks before each
 * step, put back whole (`SetSpaceBranding`), as the Mac's forge keeps it.
 */
export class SpaceAppearanceModel extends LookEditor {
    // #region Static Variables

    /** BrowserOhmStudio's undo depth: the oldest look goes past it. */
    private static readonly historyLimit = 40;

    // #endregion

    // #region Variables

    /** The Background, Accent and Pattern wells the stage shows, and the Pattern well under the sidebar settings. */
    public readonly background: SpaceWellFill;
    public readonly accent: SpaceWellFill;
    public readonly pattern: SpaceWellFill;
    public readonly patternRow: SpaceWellFill;
    /** The ohm's color layers, in the order their swatches show. */
    public readonly layers: readonly OhmLayerFill[];
    /** The sidebar pattern tiles, each wearing its pattern. */
    public readonly patternTiles: readonly PatternTile[];
    /** The ohm's parts, step by step, under More Customization. */
    public readonly studio: OhmStudioModel;

    private readonly session: Session;
    private readonly spaceId: string;
    /** The Space as the page opened on it, which stands in for it if it leaves before the page does. */
    private readonly openingSpace: SpaceState;
    private readonly edits: PacedSend<SpaceLookEdit>;
    private readonly looks: PacedSend<SpaceBranding>;
    /** The look the page opened on, which Reset goes back to for a look with no starting house. */
    private readonly openingLook: SpaceBranding;
    /** The figure the look the page opened on bears, as the core says. */
    private readonly openingCharge: OhmCharge;
    private readonly space = $derived.by(() => this.spaceIn(this.session.coreVersion));
    /** A slider drag's look, shown while it moves and until the core holds its last value. */
    private held = $state.raw<SpaceBranding | null>(null);
    private history = $state.raw<readonly SpaceBranding[]>([]);
    /** The look and paint as the drag running began, or null between drags. */
    private dragStart = $state.raw<PaintedLook | null>(null);
    private dragChanged = false;
    private opened = $state.raw<OpenedWell | null>(null);

    /** Whether More Customization shows. */
    public showsMore = $state(false);

    public get look(): SpaceBranding {
        return this.held ?? this.space.settings.look;
    }

    public get paint(): SpacePaint {
        return this.space.settings.paint;
    }

    public get isSettled(): boolean {
        return this.edits.isSettled && this.looks.isSettled;
    }

    /** The look galleries draw their tiles from: the drag's start while one runs, so they hold still. */
    public get preview(): PaintedLook {
        return this.dragStart ?? { look: this.look, paint: this.paint };
    }

    /** The look each setting's reset goes back to: the house or scheme it started from, else the look the page opened on. */
    public get defaults(): SpaceBranding {
        return this.choices?.startingLook ?? this.openingLook;
    }

    /** The figure the defaults' ohm bears, as the core says: the starting look's, else the opening look's. */
    public get defaultCharge(): OhmCharge {
        return this.choices?.startingCharge ?? this.openingCharge;
    }

    /** Whether the look's text differs from its starting look's, so its row offers a reset. */
    public get resetsText(): boolean {
        return this.look.textColorMode !== this.defaults.textColorMode;
    }

    public get canUndo(): boolean {
        return this.history.length > 0;
    }

    /** The wells the stage shows: Background and Accent, and Pattern while the sidebar draws a pattern. */
    public get stageWells(): readonly SpaceWellFill[] {
        return this.choices?.showsPattern
            ? [this.background, this.accent, this.pattern]
            : [this.background, this.accent];
    }

    /** Whether the stage shows the ohm's layers: More Customization is open on a ohm. */
    public get showsOhm(): boolean {
        return this.showsMore && this.look.iconStyle === SpaceIconStyle.layeredOhm;
    }

    /** Hands the open color popover's pending copy over at once, as the popover closes. */
    public readonly flushWell: { current: (() => void) | null } = { current: null };

    /** The color popover open now, or null. */
    public get openWell(): OpenedWell | null {
        return this.opened;
    }

    // #endregion

    // #region Constructors

    /**
     * The Appearance page of `space`, edited through `session`'s core, starting
     * from what the core answered for its look before the page showed
     * (`prepared`), if anything. Construct it while a component initializes.
     */
    public constructor(session: Session, space: SpaceState, prepared: PreparedAnswer<LookChoices> | null) {
        super(session, prepared);
        this.session = session;
        this.spaceId = space.id;
        this.openingSpace = space;
        this.edits = new PacedSend((edit) => this.sendEdit(edit));
        this.looks = new PacedSend((look) => this.sendLook(look));
        this.openingLook = untrack(() => this.look);
        this.openingCharge = untrack(() => this.paint.charge);
        this.background = new SpaceWellFill(this, SpaceWell.background, true);
        this.accent = new SpaceWellFill(this, SpaceWell.accent, false);
        this.pattern = new SpaceWellFill(this, SpaceWell.pattern, false);
        this.patternRow = new SpaceWellFill(this, SpaceWell.pattern, false);
        this.layers = OhmLayer.all.map((layer) => new OhmLayerFill(this, layer));
        this.patternTiles = SpaceBannerPattern.all.map((pattern) => new PatternTile(session, this, pattern));
        this.studio = new OhmStudioModel(this);
        $effect(() => this.releaseHeld(this.space.settings.look, this.looks.isSettled));
    }

    // #endregion

    // #region Actions - Editing

    public edit(edit: SpaceLookEdit): void {
        this.record(this.look);
        void this.sendEdit(edit).catch(() => undefined);
    }

    public editDragging(edit: SpaceLookEdit): void {
        this.beginDrag();
        this.edits.push(edit);
    }

    public dragTexture(textureStrength: number): void {
        this.drag({ textureStrength });
    }

    public write(look: SpaceBranding): void {
        this.record(this.look);
        void this.sendLook(look).catch(() => undefined);
    }

    /** The Texture slider's readout: None, Full, or how strong. */
    public textureReadout(value: number): string {
        if (value <= 0) return "None";
        return value >= 1 ? "Full" : `${Math.round(value * 100)}%`;
    }

    /** Moves one of the look's settings, a step of a slider's drag, shown at once. */
    public drag(settings: LookSettings): void {
        this.beginDrag();
        this.held = { ...this.look, ...settings, hasCustomAppearance: true };
        this.looks.push(this.held);
    }

    /** Ends the drag running: its last value goes now, and the whole drag is one step to undo. */
    public endDrag(): void {
        this.edits.flush();
        this.looks.flush();
        const start = this.dragStart;
        this.dragStart = null;
        if (start && this.dragChanged) this.record(start.look);
        this.dragChanged = false;
    }

    /** Saves one of the look's settings, as a setting's reset does. */
    public revise(settings: LookSettings): void {
        this.write({ ...this.look, ...settings, hasCustomAppearance: true });
    }

    /** Draws `pattern` on the sidebar. */
    public choosePattern(pattern: SpaceBannerPattern): void {
        this.edit(BannerPatternEdit({ pattern }));
    }

    /** Finishes the ohm `finish`'s way. */
    public chooseFinish(finish: OhmFinishChoice): void {
        this.edit(OhmFinishEdit({ finish }));
    }

    /** Gives the look `ohm`, as a Ohm Studio part does. */
    public writeOhm(ohm: SpaceOhm): void {
        this.write({ ...this.look, ohm, hasCustomAppearance: true });
    }

    /** A new ohm and colors, as Shuffle makes them, from a random seed. */
    public shuffle(): void {
        this.edit(ShuffleEdit({ seed: Math.floor(Math.random() * 2 ** 31) }));
    }

    /** The ohm wears the Space's colors again. */
    public followSpaceColors(): void {
        this.edit(FollowSpaceColorsEdit());
    }

    /** Puts back the look before the last step. */
    public undo(): void {
        const previous = this.history.at(-1);
        if (!previous) return;
        this.history = this.history.slice(0, -1);
        void this.sendLook(previous).catch(() => undefined);
    }

    /** A symbol or emoji for the Space's icon, which stops it drawing a ohm. */
    public wear(symbol: string): void {
        const settings = this.space.settings;
        void this.core
            .send(
                SetSpaceIdentity({
                    workspaceId: this.session.workspaceId,
                    spaceId: this.spaceId,
                    name: settings.name,
                    symbol,
                    accent: settings.accent,
                }),
            )
            .catch(() => undefined);
        if (this.look.iconStyle !== SpaceIconStyle.simpleSymbol) {
            this.write({ ...this.look, iconStyle: SpaceIconStyle.simpleSymbol, hasCustomAppearance: true });
        }
    }

    private beginDrag(): void {
        this.dragStart ??= { look: this.look, paint: this.paint };
        this.dragChanged = true;
    }

    private record(look: SpaceBranding): void {
        this.history = [...this.history, look].slice(-SpaceAppearanceModel.historyLimit);
    }

    private sendEdit(lookEdit: SpaceLookEdit): Promise<unknown> {
        return this.core.send(
            EditSpaceLook({ workspaceId: this.session.workspaceId, spaceId: this.spaceId, lookEdit }),
        );
    }

    private sendLook(branding: SpaceBranding): Promise<unknown> {
        return this.core.send(
            SetSpaceBranding({ workspaceId: this.session.workspaceId, spaceId: this.spaceId, branding }),
        );
    }

    /** Lets a slider's look go once the core holds its last value and no drag runs. */
    private releaseHeld(_look: SpaceBranding, settled: boolean): void {
        untrack(() => {
            if (settled && !this.dragStart) this.held = null;
        });
    }

    // #endregion

    // #region Actions - Wells

    /** Opens `fill`'s color popover under `element`, or closes it when it is that swatch's. */
    public toggleWell(fill: EditedFill, element: HTMLElement): void {
        const wasOpen = this.opened?.element === element;
        this.closeWell();
        if (!wasOpen) this.opened = { fill, anchor: element.getBoundingClientRect(), element };
    }

    /** A ohm layer's swatch: its popover where the ohm draws the layer, else the step that adds it. */
    public pressLayer(layer: OhmLayerFill, element: HTMLElement): void {
        if (layer.isDrawn) this.toggleWell(layer, element);
        else this.openStep(layer.enablingStep);
    }

    /** Closes the color popover open, ending its drag. */
    public closeWell(): void {
        if (!this.opened) return;
        this.flushWell.current?.();
        this.opened = null;
        this.endDrag();
    }

    /** Whether `fill`'s popover is the one open. */
    public isOpen(fill: EditedFill): boolean {
        return this.opened?.fill === fill;
    }

    /** Shows More Customization at `step`. */
    public openStep(step: OhmStudioStep): void {
        this.studio.open(step);
        this.showsMore = true;
    }

    /** Shows or hides More Customization. */
    public toggleMore(trigger: HTMLElement): void {
        this.closeWell();
        this.showsMore = !this.showsMore;
        const page = trigger.closest(".space-appearance");
        trigger.closest(".settings-scroll")?.scrollTo(0, 0);
        if (trigger === document.activeElement) {
            requestAnimationFrame(() => {
                const target = this.showsMore ? ".forge-back" : ".forge-more";
                page?.querySelector<HTMLElement>(target + ":not([inert] *)")?.focus();
            });
        }
    }

    // #endregion

    // #region Mutators

    /** The Space the page edits, as the read model holds it at `_version`, or as it opened while it leaves. */
    private spaceIn(_version: number): SpaceState {
        return this.session.core.state.space(this.session.workspaceId, this.spaceId) ?? this.openingSpace;
    }

    // #endregion
}
