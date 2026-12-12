import {
    NavigationError,
    NavigationFailed,
    PageMediaActivity,
    PageMixedContent,
    type PageState,
    PageStateChanged,
} from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

import type { Session } from "../Session";

/** Supplies the loading and failure reports that the snapshot pages cannot produce on demand. */
export class EnginePageSnapshotFixture {
    // #region Variables

    /** The development engine registered to report the fixture page's changes. */
    private readonly engine: RegisteredEngine;

    /** Owns the fixture's page and its core read model. */
    private readonly session: Session;

    // #endregion

    // #region Constructors

    /** Keeps the engine and the workspace whose page the scenes drive. */
    private constructor(engine: RegisteredEngine, session: Session) {
        this.engine = engine;
        this.session = session;
    }

    // #endregion

    // #region Actions - Reporting

    /** Exposes page reports only when the development session asked for them. */
    public static install(engine: RegisteredEngine, session: Session): void {
        Object.assign(globalThis, { ohmEnginePageSnapshotFixture: new EnginePageSnapshotFixture(engine, session) });
    }

    /** Reports that the page's next navigation is pending. */
    public loading(tabId: string, pendingUrl: string): Promise<void> {
        const page = this.pageOf(tabId);
        return this.engine.report(
            PageStateChanged({
                pageId: page.id,
                snapshot: {
                    url: page.live.url,
                    pendingUrl,
                    title: page.live.title,
                    isLoading: true,
                    security: {
                        cryptographicScheme: true,
                        connectionJudged: true,
                        certificateError: false,
                        engineWarns: false,
                        mixedContent: PageMixedContent.None,
                        maliciousContent: false,
                        errorPage: false,
                    },
                    media: PageMediaActivity.None,
                },
            }),
        );
    }

    /** Reports that the pending navigation timed out and replaced the document. */
    public timedOut(tabId: string, url: string): Promise<void> {
        return this.engine.report(
            NavigationFailed({
                pageId: this.pageOf(tabId).id,
                failure: {
                    error: NavigationError.timedOut,
                    url,
                    replacedDocument: true,
                    domain: "OhmSnapshot",
                    code: -1009n,
                },
            }),
        );
    }

    /** Resolves the tab's page in the fixture's workspace. */
    private pageOf(tabId: string): PageState {
        const { core, workspaceId } = this.session;
        const page = [...core.state.pages.values()].find(
            (candidate) => candidate.workspaceId === workspaceId && candidate.tabId === tabId,
        );
        if (!page) throw new Error("The snapshot engine has no page for the requested tab.");
        return page;
    }

    // #endregion
}
