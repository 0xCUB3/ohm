import { untrack } from "svelte";

import {
    DimmedSpaces,
    type DimmedSpacesAnswer,
    type SpaceBranding,
    type SpacePaint,
    type SpaceState,
    type SpaceTextTone,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import { CoreAnswer } from "../core/CoreAnswer.svelte";
import type { CoreConnection } from "../Session";

// #region Types

/** What the paints read of the window's session: the core it asks, this device's appearance and its workspace. */
interface PaintedSession extends CoreConnection {
    readonly appearance: WindowAppearance;
    readonly workspaceId: string;
}

/** A Space's dimmed paint as the core answered it, and the look it was answered for. */
interface HeldPaint {
    readonly paint: SpacePaint;
    readonly look: SpaceBranding;
}

/** The dimmed paints the core last answered, by Space, and how far the device dimmed Space colors when they came in. */
interface HeldPaints {
    readonly paints: ReadonlyMap<string, HeldPaint>;
    readonly dimming: number;
}

// #endregion

/**
 * The paint each Space wears as this window draws it, as the Mac's
 * `SpaceBranding.shown`: the Space's own paint, which arrives with its
 * settings, or, while the window draws dark and the device dims Space colors,
 * the dimmed paint the core answers for the workspace (`DimmedSpaces`). This
 * object only chooses between them; every color in either is the core's.
 *
 * It asks for the dimmed paints whenever the device dims Space colors, light
 * window or dark, so they are in before a window turns dark. A window draws
 * dimmed only once the dimmed paints are in, and keeps the ones it holds, with
 * the looks they were answered for, until newer ones are in, so as the dimming
 * or a look changes every frame draws one look at one dimming throughout, its
 * pattern, colors and fade alike, and none waits on the core.
 * It lives as long as its session, until `dispose()`.
 */
export class SpacePaints {
    // #region Variables

    private readonly core: OhmKernel;
    private readonly appearance: WindowAppearance;
    private readonly workspaceId: string;
    private readonly answer: CoreAnswer<DimmedSpaces>;
    private readonly ready: Promise<void>;
    private readonly release: () => void;

    /** The dimmed paints the window holds, or null before the core has answered them or when nothing dims. */
    private readonly held = $derived.by(() => this.holding(this.answer.current));

    /** The dimmed paints this window draws now: it draws dark, the device dims Space colors, and they are in. */
    private readonly shown = $derived.by(() =>
        this.appearance.readsDark && this.appearance.current.dimsSpaceColorsInDark ? this.held : null,
    );

    /** Whether the first frame can use the Space's own paint or the core has answered its dimmed paint. */
    private readonly isReady = $derived.by(
        () =>
            !this.appearance.readsDark ||
            !this.appearance.current.dimsSpaceColorsInDark ||
            this.answer.current !== null ||
            this.answer.refusal !== null,
    );

    // #endregion

    // #region Constructors

    public constructor(session: PaintedSession) {
        this.core = session.core;
        this.appearance = session.appearance;
        this.workspaceId = session.workspaceId;
        let settle: () => void = () => undefined;
        this.ready = new Promise((resolve) => (settle = resolve));
        // The window's session outlives every component, so the answer is held in a root of its own.
        const asked: { answer: CoreAnswer<DimmedSpaces> | null } = { answer: null };
        this.release = $effect.root(() => {
            asked.answer = new CoreAnswer(session, () => this.question());
            $effect(() => this.settleWhenReady(settle));
        });
        // $effect.root runs its function before it returns, so the answer is held by here.
        if (!asked.answer) throw new Error("The Space paints were not held.");
        this.answer = asked.answer;
    }

    // #endregion

    // #region Actions - Paint

    /** The paint `space` wears in this window: dimmed while the window dims, else its own. */
    public of(space: SpaceState): SpacePaint {
        return this.shown?.paints.get(space.id)?.paint ?? space.settings.paint;
    }

    /** The look `space` is drawn in with its paint: the one its dimmed paint was answered for, else its own. */
    public lookOf(space: SpaceState): SpaceBranding {
        return this.shown?.paints.get(space.id)?.look ?? space.settings.look;
    }

    /**
     * The readability fade `space`'s banner wears in this window: its look's,
     * eased out as far as the shown paints were dimmed, as the Mac's
     * `SpaceBranding.appearing(in:dimming:)` eases it. The core's dimmed paint
     * carries the tone the eased fade gives but not the fade itself, so this
     * one factor is still applied here.
     */
    public fadeOf(space: SpaceState): number {
        return this.lookOf(space).readabilityFade * (1 - (this.shown?.dimming ?? 0));
    }

    /** The tone `space`'s text reads in over its colors in this window, light or dark. */
    public toneOf(space: SpaceState): SpaceTextTone {
        const paint = this.of(space);
        return this.appearance.readsDark ? paint.toneInDarkWindow : paint.toneInLightWindow;
    }

    /** Settles once the window can draw every Space as it should: at once, or once the dimmed paints are in. */
    public whenReady(): Promise<void> {
        return this.ready;
    }

    /** Stops holding the dimmed paints, once the session they were held for ends. */
    public dispose(): void {
        this.release();
    }

    // #endregion

    // #region Actions - Asking

    /** The question for the dimmed paints, asked only while the device dims Space colors. */
    private question(): DimmedSpaces | null {
        return this.appearance.current.dimsSpaceColorsInDark ? DimmedSpaces({ workspaceId: this.workspaceId }) : null;
    }

    /**
     * `answer`'s paints by Space, each with the look its Space wore, and the
     * dimming the device had, as they came in, which the core answered them for.
     */
    private holding(answer: DimmedSpacesAnswer | null): HeldPaints | null {
        if (answer === null) return null;
        const dimming = untrack(() => this.appearance.current.darkSpaceDimming);
        const paints = new Map<string, HeldPaint>();
        for (const dimmed of answer.spaces) {
            const space = this.core.state.space(this.workspaceId, dimmed.spaceId);
            if (space) paints.set(dimmed.spaceId, { paint: dimmed.paint, look: space.settings.look });
        }
        return { paints, dimming };
    }

    private settleWhenReady(settle: () => void): void {
        if (this.isReady) settle();
    }

    // #endregion
}
