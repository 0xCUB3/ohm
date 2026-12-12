import { untrack } from "svelte";

import { PageCertificates, type PageState, WebScheme } from "@ohm/contracts";

import type { Session } from "../../Session";

// #region Types

/** The page for which the window can request a native certificate. */
export interface SiteCertificateSource {
    readonly page: PageState | null;
}

/** The native reading and the document it belongs to. */
interface SiteCertificateReading {
    readonly key: string;
    readonly chain: readonly Uint8Array[];
}

// #endregion

/** Holds what the engine verified for this document and opens the existing native viewer. */
export class SiteCertificate {
    // #region Variables

    private readonly session: Session;
    private readonly source: SiteCertificateSource;
    private readonly key: string;
    private reading: SiteCertificateReading | null;

    /** Whether the platform currently holds a chain for this document. */
    public get hasCertificate(): boolean {
        return this.reading?.key === this.key && this.reading.chain.length > 0;
    }

    // #endregion

    // #region Constructors

    /** Starts following the native chain for this page, including after a same-site reload. */
    public constructor(session: Session, source: SiteCertificateSource) {
        this.session = session;
        this.source = source;
        this.key = $derived(this.documentKey());
        this.reading = $state.raw(null);
        $effect(() => this.read(this.key));
    }

    // #endregion

    // #region Actions - Certificates

    /** The chain changes with the document, security reading, and the completion of a load. */
    private documentKey(): string {
        const page = this.source.page;
        return page?.siteControlDocument?.withCertificate.reviewTitle
            ? `${page.id}|${page.siteControlDocument.revision}|${page.live.security.name}|${page.live.isLoading}`
            : "";
    }

    /** Reads only the address's current native chain, ignoring replies from a replaced document. */
    private read(key: string): (() => void) | undefined {
        const page = untrack(() => this.source.page);
        const origin = page?.siteControlDocument?.origin;
        if (!page || !key || !origin || !WebScheme.named(origin.scheme)?.isSecure) return;
        if (!this.session.shell && !this.session.engine?.siteControlsSnapshot) return;
        let current = true;
        void this.session.core.request(PageCertificates({ pageId: page.id })).then(
            (answer) => {
                if (current) this.reading = { key, chain: answer.certificates };
            },
            () => {
                if (current) this.reading = null;
            },
        );
        return () => {
            current = false;
        };
    }

    /** Displays the current native certificate, if it is still held. */
    public review(): void {
        if (this.reading?.key === this.key && this.reading.chain.length > 0)
            void this.session.shell?.certificate(this.reading.chain);
    }

    // #endregion
}
