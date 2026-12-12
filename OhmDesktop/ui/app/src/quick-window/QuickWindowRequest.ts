import type { ShellTransport } from "@ohm/core-client";

// #region Types

/** A request as the shell keeps it, in JSON, before it is read. */
interface QuickWindowRequestPayload {
    readonly workspaceId?: unknown;
    readonly windowId?: unknown;
    readonly spaceId?: unknown;
    readonly isPrivate?: unknown;
    readonly pageId?: unknown;
    readonly input?: unknown;
}

// #endregion

/**
 * What a Quick Window shows, as the window that opens it describes it, the
 * Mac's `BrowserQuickWindowRequest`: the Space it browses, the browser window
 * its pages open beside, and either the page the core adopted for a window a
 * page asked for or what the person asked it to open. The shell keeps it as
 * JSON and hands it back to the Quick Window's own interface (`hello.quick`).
 */
export class QuickWindowRequest {
    // #region Variables

    /** The workspace whose Space the window browses, as the core names it. */
    public readonly workspaceId: string;

    /** The browser window beside this Quick Window, if it opened beside one. */
    public readonly windowId: string | null;

    public readonly spaceId: string;

    /** Whether the workspace is private browsing, whose Spaces only the private window's read model holds. */
    public readonly isPrivate: boolean;

    /** The page the core adopted for a window a page asked for, which the window shows as it is. */
    public readonly pageId: string | null;

    /** What the window opens, an address or words to search for, or null for an empty Quick Window. */
    public readonly input: string | null;

    /** The request as the shell keeps it. */
    public get text(): string {
        return JSON.stringify({
            workspaceId: this.workspaceId,
            windowId: this.windowId,
            spaceId: this.spaceId,
            isPrivate: this.isPrivate,
            pageId: this.pageId,
            input: this.input,
        });
    }

    // #endregion

    // #region Constructors

    public constructor(fields: {
        readonly workspaceId: string;
        readonly windowId: string | null;
        readonly spaceId: string;
        readonly isPrivate: boolean;
        readonly pageId: string | null;
        readonly input: string | null;
    }) {
        this.workspaceId = fields.workspaceId;
        this.windowId = fields.windowId;
        this.spaceId = fields.spaceId;
        this.isPrivate = fields.isPrivate;
        this.pageId = fields.pageId;
        this.input = fields.input;
    }

    // #endregion

    // #region Actions - Wire

    /** The request `text` describes, or null for anything else. */
    public static read(text: string | null): QuickWindowRequest | null {
        if (!text) return null;
        let parsed: unknown;
        try {
            parsed = JSON.parse(text);
        } catch {
            return null;
        }
        if (parsed === null || typeof parsed !== "object") return null;
        const payload = parsed as QuickWindowRequestPayload;
        const { workspaceId, windowId, spaceId } = payload;
        if (typeof workspaceId !== "string" || typeof spaceId !== "string") return null;
        if (windowId !== null && typeof windowId !== "string") return null;
        return new QuickWindowRequest({
            workspaceId,
            windowId,
            spaceId,
            isPrivate: payload.isPrivate === true,
            pageId: typeof payload.pageId === "string" ? payload.pageId : null,
            input: typeof payload.input === "string" ? payload.input : null,
        });
    }

    // #endregion

    // #region Actions - Opening

    /**
     * Opens a Quick Window for this request over the window `shell` speaks
     * for, or, for a link another app handed Ohm (`fromApp`), over the
     * window the person was in there, as the Mac's `openQuickWindow`. Answers
     * whether it opened.
     */
    public async open(shell: ShellTransport, fromApp = false): Promise<boolean> {
        return (await shell.openQuickWindow(this.text, fromApp)) !== null;
    }

    /** An empty Quick Window in the same Space, beside the same browser window, as the Mac's `.empty`. */
    public emptied(spaceId: string): QuickWindowRequest {
        return new QuickWindowRequest({ ...this, spaceId, pageId: null, input: null });
    }

    // #endregion
}
