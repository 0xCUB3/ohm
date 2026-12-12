/**
 * Where an element rests, as its computed style reads it: what a transition
 * that starts or ends there leaves as it is. The style is live, so each read
 * answers what the element shows at that moment.
 */
export class RestingStyle {
    // #region Static Variables

    /** The positions that already take an element out of the layout. */
    private static readonly outOfFlow: ReadonlySet<string> = new Set(["absolute", "fixed"]);

    /** How CSS computes the transform of an element that has none. */
    private static readonly untransformed = "none";

    // #endregion

    // #region Variables

    private readonly style: CSSStyleDeclaration;

    /** Whether the element already stands out of the layout, so it has no place for others to take. */
    public get isOutOfFlow(): boolean {
        return RestingStyle.outOfFlow.has(this.style.position);
    }

    /** Its opacity. */
    public get opacity(): number {
        return Number(this.style.opacity);
    }

    /** The transform it rests with, which a moving pose's transform follows, or nothing. */
    public get transform(): string {
        const transform = this.style.transform;
        return transform === RestingStyle.untransformed ? "" : transform;
    }

    // #endregion

    // #region Constructors

    /** Reads `element`'s computed style. */
    public constructor(element: Element) {
        this.style = getComputedStyle(element);
    }

    // #endregion
}
