// #region Types

/** A single grain particle: unit x and y position, and point diameter. */
export type GrainSample = readonly [number, number, number];

// #endregion

/**
 * The grain particles laid over a Space banner or Setup's paper: the same
 * particles the Mac's OhmGrainTile draws, from OhmGrainGenerator's
 * SplitMix64 sequence with the seed 0xC2E57A11.
 */
export class GrainTexture {
    // #region Static Variables

    private static readonly mask = (1n << 64n) - 1n;
    private static readonly seed = 0xc2e5_7a11n;
    private static readonly sampleCount = 20_000;

    /** The Mac's particles, as unit positions and point diameters. */
    public static readonly samples: readonly GrainSample[] = GrainTexture.generate();

    // #endregion

    // #region Actions - Sampling

    private static generate(): readonly GrainSample[] {
        let state = GrainTexture.seed;
        const next = (): number => {
            state = (state + 0x9e37_79b9_7f4a_7c15n) & GrainTexture.mask;
            let value = state;
            value = ((value ^ (value >> 30n)) * 0xbf58_476d_1ce4_e5b9n) & GrainTexture.mask;
            value = ((value ^ (value >> 27n)) * 0x94d0_49bb_1331_11ebn) & GrainTexture.mask;
            value ^= value >> 31n;
            return Number(value) / Number(GrainTexture.mask);
        };
        const samples: GrainSample[] = [];
        for (let index = 0; index < GrainTexture.sampleCount; index++) {
            const x = next();
            const y = next();
            samples.push([x, y, 0.85 + next() * 1.5]);
        }
        return samples;
    }

    // #endregion
}
