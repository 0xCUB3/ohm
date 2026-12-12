import { untrack } from "svelte";

import { type ExternalApplicationChoice, ExternalApplicationHandoff, PreparedCopiedLink } from "@ohm/contracts";
import type { ShellExternalApplication, ShellTransport } from "@ohm/core-client";

import type { Session } from "../../Session";
import type { PromptedQuestions } from "../questions/WindowQuestions.svelte";
import { ExternalApplicationQuestion } from "./ExternalApplicationQuestion";

// #region Types

interface ExternalApplicationSource {
    readonly offer: ShellExternalApplication;
    readonly spaceId: string;
    readonly documentRevision: bigint | undefined;
}

// #endregion

/** Presents the core's hand-off question for the document the host is still holding. */
export class ExternalApplicationPrompts implements PromptedQuestions {
    // #region Variables

    private readonly session: Session;
    private readonly shell: ShellTransport | null;
    private readonly showsPage: (pageId: string) => boolean;
    private source = $state.raw<ExternalApplicationSource | null>(null);
    private question = $state.raw<ExternalApplicationQuestion | null>(null);

    public readonly prioritySheet = null;

    public get sheet(): ExternalApplicationQuestion | null {
        const source = this.source;
        return source && this.stillShows(source) ? this.question : null;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, showsPage: (pageId: string) => boolean) {
        this.session = session;
        this.showsPage = showsPage;
        this.shell = session.shell;
        const shell = this.shell;
        if (!shell) return;
        const receive = (offer: ShellExternalApplication): void => {
            void this.requested(offer);
        };
        shell.onExternalApplication = receive;
        $effect(() => {
            const source = this.source;
            if (source && !this.stillShows(source)) untrack(() => this.cancel(source));
        });
        $effect(() => () => {
            if (shell.onExternalApplication === receive) shell.onExternalApplication = undefined;
            if (this.source) this.cancel(this.source);
        });
    }

    // #endregion

    // #region Actions - Handing off

    private async requested(offer: ShellExternalApplication): Promise<void> {
        if (this.source) this.cancel(this.source);
        const page = this.session.state.pages.get(offer.pageId);
        if (!page) {
            await this.shell?.finishExternalApplication(offer.request, null);
            return;
        }
        const source = { offer, spaceId: page.spaceId, documentRevision: page.siteControlDocument?.revision };
        this.source = source;
        await this.resolve(source, null);
    }

    private async resolve(source: ExternalApplicationSource, choice: ExternalApplicationChoice | null): Promise<void> {
        const { offer, spaceId } = source;
        try {
            const plan = await this.session.core.query(
                ExternalApplicationHandoff({
                    windowId: this.session.quick ? this.session.shellWindowId : this.session.windowId,
                    pageId: offer.pageId,
                    spaceId,
                    origin: offer.origin,
                    destination: offer.destination,
                    choice,
                }),
            );
            if (this.source !== source || !this.stillShows(source)) {
                this.cancel(source);
                return;
            }
            if (plan.prompt) {
                this.question = new ExternalApplicationQuestion(offer.request, plan.prompt, (answer) => {
                    this.question = null;
                    void this.resolve(source, answer);
                });
                return;
            }
            if (!plan.opens) {
                this.cancel(source);
                return;
            }
            const link = await this.session.core.query(PreparedCopiedLink({ url: offer.destination, title: null }));
            if (this.source !== source || !this.stillShows(source)) {
                this.cancel(source);
                return;
            }
            this.source = null;
            if (await this.shell?.finishExternalApplication(offer.request, link.cleanedUrl)) {
                if (plan.remember) await this.session.core.sendQuietly(plan.remember);
            }
        } catch (error) {
            this.cancel(source);
            throw error;
        }
    }

    private stillShows(source: ExternalApplicationSource): boolean {
        const page = this.session.state.pages.get(source.offer.pageId);
        return (
            page?.spaceId === source.spaceId &&
            page.siteControlDocument?.revision === source.documentRevision &&
            this.showsPage(source.offer.pageId)
        );
    }

    private cancel(source: ExternalApplicationSource): void {
        if (this.source === source) {
            this.source = null;
            this.question = null;
        }
        void this.shell?.finishExternalApplication(source.offer.request, null);
    }

    // #endregion
}
