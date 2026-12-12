import { untrack } from "svelte";
import { SvelteMap } from "svelte/reactivity";

import {
    EnginePresentationResponder,
    type PageLoadingChanged,
    type PageNavigationCommitted,
    type PageNavigationFailed,
    type PageNavigationStarted,
    PagePhase,
    type PageRendererGone,
    ReaderModeBridge,
    ReaderModeState,
    type ReaderModeStep,
    type ReaderModeSteps,
} from "@ohm/contracts";
import { ShellRequest, type ShellTransport } from "@ohm/core-client";

import type { Session } from "../../Session";
import { WindowNotices } from "../../WindowNotices";
import { WindowFrameState } from "../WindowFrameState";

// #region Types

interface ReaderPageSource {
    readonly livePageIds: ReadonlySet<string>;
}

interface ReaderEvaluation {
    readonly id: string;
    readonly step: ReaderModeStep;
}

interface ReaderDocument {
    readonly key: string;
    readonly isActive: boolean;
}

// #endregion

/** The window's isolated Reader sessions, as the Mac's BrowserReaderModeSession keeps them per live page. */
export class WindowReaderMode extends EnginePresentationResponder {
    // #region Static Variables

    private static readonly windows = new WeakMap<Session, WindowReaderMode>();

    // #endregion

    // #region Variables

    private readonly shell: ShellTransport | null;
    private readonly source: ReaderPageSource;
    private readonly states = new SvelteMap<string, ReaderModeState>();
    private readonly documentKeys = new Map<string, string>();
    private readonly evaluations = new Map<string, ReaderEvaluation>();
    private steps = $state.raw<ReaderModeSteps>();

    // #endregion

    // #region Constructors

    public constructor(session: Session, source: ReaderPageSource) {
        super();
        this.shell = session.shell;
        this.source = source;
        WindowReaderMode.windows.set(session, this);
        const shell = session.shell;
        if (!shell) return;

        void session.core.query(ReaderModeBridge()).then(
            (steps) => (this.steps = steps),
            () => undefined,
        );
        $effect(() => {
            const pages = session.state.pages;
            const shown = source.livePageIds;
            const steps = this.steps;
            untrack(() => {
                for (const pageId of this.states.keys()) {
                    if (!shown.has(pageId)) this.forget(pageId);
                }
                if (!steps) return;
                for (const pageId of shown) {
                    const page = pages.get(pageId);
                    if (
                        page?.phase === PagePhase.live &&
                        page.live.url &&
                        !page.live.isLoading &&
                        !this.states.has(pageId)
                    )
                        this.probe(pageId);
                }
            });
        });
        // Another window may have changed Reader while both selected the same tab.
        $effect(() => {
            if (!WindowFrameState.frameOf(shell).active) return;
            untrack(() => {
                for (const pageId of source.livePageIds) {
                    if (this.state(pageId).canToggle) this.probe(pageId);
                }
            });
        });
    }

    // #endregion

    // #region Actions - Commands

    public static of(session: Session): WindowReaderMode | undefined {
        return WindowReaderMode.windows.get(session);
    }

    public state(pageId: string | null): ReaderModeState {
        return (pageId && this.follows(pageId) && this.states.get(pageId)) || ReaderModeState.unavailable;
    }

    public toggle(pageId: string): void {
        const state = this.state(pageId);
        const key = this.documentKeys.get(pageId);
        const pending = this.evaluations.get(pageId);
        if (!this.steps || !state.canToggle || !key || (pending && pending.step !== this.steps.probe)) return;
        const operation = state.isActive ? ShellRequest.hideReaderMode : ShellRequest.showReaderMode;
        this.evaluate(operation, pageId, key, state.isActive ? this.steps.hide : this.steps.show);
    }

    // #endregion

    // #region Actions - Documents

    public override pageNavigationStarted(report: PageNavigationStarted): void {
        this.invalidate(report.pageId);
    }

    public override pageNavigationFailed(report: PageNavigationFailed): void {
        this.invalidate(report.pageId);
    }

    public override pageRendererGone(report: PageRendererGone): void {
        this.invalidate(report.pageId);
    }

    public override pageNavigationCommitted(report: PageNavigationCommitted): void {
        if (!report.isLoading) this.probe(report.pageId);
    }

    public override pageLoadingChanged(report: PageLoadingChanged): void {
        if (!report.isLoading) this.probe(report.pageId);
    }

    private probe(pageId: string): void {
        if (!this.steps || !this.follows(pageId)) return;
        const current = this.evaluations.get(pageId);
        if (current && current.step !== this.steps.probe) return;
        const state = this.state(pageId);
        this.evaluate(
            ShellRequest.probeReaderMode,
            pageId,
            crypto.randomUUID(),
            this.steps.probe,
            state.canToggle ? state : this.steps.probe.pending,
        );
    }

    private follows(pageId: string): boolean {
        return this.source.livePageIds.has(pageId);
    }

    private invalidate(pageId: string): void {
        if (!this.follows(pageId)) return;
        this.forget(pageId);
        this.states.set(pageId, ReaderModeState.unavailable);
    }

    private forget(pageId: string): void {
        this.states.delete(pageId);
        this.documentKeys.delete(pageId);
        this.evaluations.delete(pageId);
    }

    // #endregion

    // #region Actions - Evaluating

    private evaluate(
        operation: ShellRequest,
        pageId: string,
        key: string,
        step: ReaderModeStep,
        pending: ReaderModeState = step.pending,
    ): void {
        if (!this.shell) return;
        const evaluation = { id: crypto.randomUUID(), step };
        this.evaluations.set(pageId, evaluation);
        this.states.set(pageId, pending);
        void this.shell.readerMode(operation, pageId, key).then(
            (answer) => this.settle(pageId, evaluation.id, answer),
            () => this.settle(pageId, evaluation.id, null),
        );
    }

    private settle(pageId: string, evaluationId: string, answer: ReaderDocument | false | null): void {
        const evaluation = this.evaluations.get(pageId);
        if (!evaluation || evaluation.id !== evaluationId || !this.follows(pageId)) return;
        this.evaluations.delete(pageId);
        const { step } = evaluation;
        if (answer) {
            this.states.set(pageId, answer.isActive ? ReaderModeState.active : step.success);
            this.documentKeys.set(pageId, answer.key);
            return;
        }
        const state = answer === false ? ReaderModeState.unavailable : step.failure;
        this.states.set(pageId, state);
        if (!state.canToggle) this.documentKeys.delete(pageId);
        if (step.failureMessage && state === step.failure) WindowNotices.shared.postFailure(step.failureMessage);
    }

    // #endregion
}
