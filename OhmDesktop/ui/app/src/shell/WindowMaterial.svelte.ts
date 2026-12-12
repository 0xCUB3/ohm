import { type SpaceState, visitSurfaceMaterial, visitSurfaceTone } from "@ohm/contracts";
import { ShellWindowMaterial } from "@ohm/core-client";
import { DesignStylesheet } from "@ohm/design";

import type { Session } from "../Session";
import { WindowFrameState } from "./WindowFrameState";

// #region Types

interface MaterialSpace {
    readonly space: SpaceState | undefined;
}

// #endregion

/** Reads the Mac's OhmSurfaceMaterial and OhmSurfaceTone for the desktop window. */
export class WindowMaterial {
    // #region Variables

    private readonly session: Session;
    private readonly source: MaterialSpace;

    private readonly prefix = $derived.by(() =>
        DesignStylesheet.materialPrefix(this.session.appearance.current.surfaceMaterial.name),
    );

    private readonly backdrop = $derived.by(() =>
        visitSurfaceMaterial(this.session.appearance.current.surfaceMaterial, {
            ultraThin: () => ShellWindowMaterial.acrylic,
            thin: () => ShellWindowMaterial.acrylic,
            regular: () => ShellWindowMaterial.mica,
            thick: () => ShellWindowMaterial.mica,
            ultraThick: () => ShellWindowMaterial.mica,
        }),
    );

    private readonly forcedDark = $derived.by(() =>
        visitSurfaceTone(this.session.appearance.current.surfaceTone, {
            automatic: () => undefined,
            light: () => false,
            dark: () => true,
            system: () => this.session.appearance.readsDark,
        }),
    );

    /** Which scheme material uses, or undefined when each Space supplies its own. */
    public get forcedScheme(): string | undefined {
        const dark = this.forcedDark;
        if (dark === undefined) return undefined;
        return dark ? "dark" : "light";
    }

    public readonly isNative = $derived.by(() => {
        const shell = this.session.shell;
        return !!shell && WindowFrameState.frameOf(shell).hasWindowMaterial === true;
    });

    public readonly lightFill = $derived(`var(${this.prefix}-light)`);
    public readonly darkFill = $derived(`var(${this.prefix}-dark)`);
    public readonly filter = $derived(`var(${this.prefix}-filter)`);

    // #endregion

    // #region Constructors

    public constructor(session: Session, source: MaterialSpace) {
        this.session = session;
        this.source = source;
        $effect(() => this.followBackdrop());
    }

    // #endregion

    // #region Actions - Window backdrop

    private followBackdrop(): void {
        const shell = this.session.shell;
        const space = this.source.space;
        if (!shell || !space) return;
        const dark = this.forcedDark ?? this.session.paints.toneOf(space).readsLight;
        void shell.setWindowMaterial(this.backdrop, dark);
    }

    // #endregion
}
