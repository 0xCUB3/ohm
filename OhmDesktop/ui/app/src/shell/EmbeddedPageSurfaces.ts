import type { Session } from "../Session";

/**
 * Remembers the Chromium surface content id each page embeds as for as long as
 * it lives, so a card the Space pager brings in embeds a previously shown page
 * at once before sliding.
 */
export class EmbeddedPageSurfaces {
    // #region Static Variables

    /** The window's shared map of page ids to embedded surface content ids. */
    public static readonly shared = new EmbeddedPageSurfaces();

    // #endregion

    // #region Variables

    private readonly contentIds: Map<string, string>;

    // #endregion

    // #region Constructors

    /** Creates an empty surface content-id cache. */
    public constructor() {
        this.contentIds = new Map();
    }

    // #endregion

    // #region Actions - Lookup

    /** The surface `pageId` embeds as, where the shell has already reported it. */
    public known(pageId: string): string | undefined {
        return this.contentIds.get(pageId);
    }

    /** Registers this shell as the page's embedder and remembers the surface it returns. */
    public async pageContentId(session: Session, pageId: string, signal?: AbortSignal): Promise<string | null> {
        if (session.guests) return session.guests.surfaces.get(pageId) ?? null;
        const content = await session.shell?.embed(pageId, signal);
        if (content) this.contentIds.set(pageId, content);
        return content ?? null;
    }

    // #endregion
}
