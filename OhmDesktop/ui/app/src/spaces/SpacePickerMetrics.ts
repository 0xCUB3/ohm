/** The Mac's OhmSpaceIconPickerMetrics scaled for a desktop segment. */
export class SpacePickerMetrics {
    // #region Variables

    /** The track height including its padding. */
    public readonly height: number;

    /** The horizontal and vertical inset from track to segment. */
    public readonly trackPadding: number;

    /** The radius of a segment. */
    public readonly cornerRadius: number;

    /** The width of a segment in CSS pixels. */
    public readonly segmentWidth: number;

    /** The height of a segment in CSS pixels. */
    public readonly segmentHeight: number;

    /** The track's corner concentric with the segment inside it. */
    public get wellRadius(): number {
        return this.cornerRadius + this.trackPadding;
    }

    // #endregion

    // #region Constructors

    /** Scales the chosen segment width while preserving the shape of the track. */
    public constructor(baseWidth: number, scale: number) {
        this.segmentHeight = 2 * Math.round((30 * scale) / 2);
        const shape = this.segmentHeight / 30;
        this.trackPadding = Math.round(3 * shape);
        this.segmentWidth = 2 * Math.round((baseWidth * scale) / 2);
        this.height = this.segmentHeight + 2 * this.trackPadding;
        this.cornerRadius = 8 * shape;
    }

    // #endregion

    // #region Actions - Measuring

    /** The width of the track with `count` segments. */
    public contentWidth(count: number): number {
        return count > 0 ? 2 * this.trackPadding + count * this.segmentWidth : 0;
    }

    // #endregion
}
