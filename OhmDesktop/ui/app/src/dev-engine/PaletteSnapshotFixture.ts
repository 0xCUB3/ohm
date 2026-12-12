import type { ShellFetched } from "@ohm/core-client";

import { SpacePager } from "../spaces/SpacePager";

// #region Types

interface PaletteSnapshotFixtureHost {
    ohmPaletteSnapshotFixture?: PaletteSnapshotFixture;
}

// #endregion

/** The desktop snapshot harness's offline provider reply and held swipe. */
export class PaletteSnapshotFixture {
    // #region Static Variables

    /** The one query with a fixture response. */
    private static readonly query = "ohm fixture";

    // #endregion

    // #region Variables

    private resume: (() => void) | undefined;

    /** Whether the fixture is waiting to deliver its response. */
    public get waiting(): boolean {
        return this.resume !== undefined;
    }

    // #endregion

    // #region Constructors

    private constructor() {
        this.resume = undefined;
    }

    // #endregion

    // #region Actions - Fetching

    /** Installs the fixture only in the development harness session that requests it. */
    public static requested(): PaletteSnapshotFixture | undefined {
        if (!new URLSearchParams(location.search).has("paletteSnapshotFixture")) return;
        const host = globalThis as PaletteSnapshotFixtureHost;
        return (host.ohmPaletteSnapshotFixture ??= new PaletteSnapshotFixture());
    }

    /** Returns the offline result for the scene's query. */
    public async fetchText(address: string): Promise<ShellFetched> {
        const query = new URL(address).searchParams.get("q");
        if (query !== PaletteSnapshotFixture.query) {
            return { status: 204, text: null, entityTag: null, lastModified: null, tooLarge: false };
        }
        await new Promise<void>((resolve) => {
            this.resume = resolve;
        });
        return {
            status: 200,
            text: JSON.stringify([query, ["ohm fixture guide", "ohm fixture gallery"]]),
            entityTag: null,
            lastModified: null,
            tooLarge: false,
        };
    }

    /** Lets the provider's reply reach the palette. */
    public release(): void {
        const resume = this.resume;
        this.resume = undefined;
        resume?.();
    }

    // #endregion

    // #region Actions - Stand-in preview

    /** Begins a native-style swipe without lifting, so the incoming card can be captured. */
    public holdSwipe(deltaX: number): void {
        if (!SpacePager.shared.beginTracking()) throw new Error("The fixture could not begin a Space swipe.");
        SpacePager.shared.track(deltaX);
    }

    // #endregion
}
