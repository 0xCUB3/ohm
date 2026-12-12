import { ContentBridge, type ContentMessagePosted } from "@ohm/contracts";

/** The message a Peek's isolated main frame posts once it paints. */
export class PeekPaintMessage {
    // #region Static Variables

    /** The first-contentful-paint notification registered by the Peek. */
    public static readonly firstContentfulPaint = new PeekPaintMessage(ContentBridge.firstPaint.handlerName, "true");

    // #endregion

    // #region Variables

    /** The registered engine message handler. */
    private readonly handler: string;

    /** The exact serialized acknowledgement the observer sends. */
    private readonly body: string;

    // #endregion

    // #region Constructors

    /** Pairs the channel with the acknowledgement it recognizes. */
    private constructor(handler: string, body: string) {
        this.handler = handler;
        this.body = body;
    }

    // #endregion

    // #region Actions - Recognition

    /** Recognizes the paint acknowledgement from the main frame alone. */
    public matches(report: ContentMessagePosted): boolean {
        return report.handler === this.handler && report.frame.isMainFrame && report.body === this.body;
    }

    // #endregion
}
