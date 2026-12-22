import { untrack } from "svelte";
import { SvelteMap } from "svelte/reactivity";

import {
    BlockElement,
    ContentBridge,
    type ContentMessagePosted,
    type CosmeticFilters,
    DocumentCosmetics,
    EnginePresentationResponder,
    type PageNavigationCommitted,
    type PageRendererGone,
    type PageResource,
    PageResourceKind,
    type PageViewClosed,
    UnblockElement,
} from "@ohm/contracts";
import type { ShellTransport } from "@ohm/core-client";
import { brandTheme } from "@ohm/design";

import type { Session } from "../../Session";
import { ElementPicker, type ElementPickerReport } from "./ElementPicker.svelte";

// #region Types

/** The pages a window shows, whose documents its cosmetic bridge runs in. */
export interface CosmeticPages {
    readonly livePageIds: ReadonlySet<string>;
}

/** A resource a document reports loading. */
interface ReportedResource {
    readonly kind?: string;
    readonly url?: string;
}

/** One message from a document's cosmetic bridge. */
interface CosmeticMessage {
    readonly url?: string;
    readonly first?: boolean;
    readonly retry?: boolean;
    readonly picker?: ElementPickerReport;
    readonly block?: string;
    readonly unblock?: string;
    readonly classes?: readonly string[];
    readonly ids?: readonly string[];
    readonly resources?: readonly ReportedResource[];
}

// #endregion

/**
 * The core's cosmetic bridge in the pages a window shows, as the Mac's
 * `BrowserCosmeticFilterSession` runs it: each document asks, as it starts
 * and as its elements appear, what it hides beyond what the engine blocks
 * (`DocumentCosmetics`), and the answer goes back to the document that
 * asked. It runs the element picker in a page's top document for the
 * picker's bar, and keeps what the person hides with it as a rule of their
 * own filters (`BlockElement`) until they undo it (`UnblockElement`). The engine installs the bridge in the page's
 * documents when the window first shows it and in the documents it loads later.
 */
export class PageCosmetics extends EnginePresentationResponder {
    // #region Static Variables

    /** Each window's bridge, by the session it is open over. */
    private static readonly windows = new WeakMap<Session, PageCosmetics>();

    private static readonly firstRetryDelay = 250;
    private static readonly maximumRetryDelay = 4_000;

    /** The scheme a page's site has where filters apply. */
    private static readonly webAddress = /^https?:/i;

    // #endregion

    // #region Variables

    private readonly session: Session;
    /** A registration attempt, successful or pending, for each retained engine page. */
    private readonly attached = new Map<string, AbortController>();
    private shown: ReadonlySet<string> = new Set();
    /** Each page's top document, where its picker runs. */
    private readonly mainFrames = new Map<string, string>();
    /** Last committed top-level URL per page, ahead of Core's `page.live.url`. */
    private readonly committedUrls = new Map<string, string>();
    /** Each page's element picker, once its top document has reported. */
    private readonly pickers = new SvelteMap<string, ElementPicker>();
    /** Incremented when a page's current document ends so stale in-flight queries drop. */
    private readonly documentGenerations = new Map<string, number>();
    /** Later batches waiting for a compiling filter, kept at their original batch size and flushed once ready. */
    private readonly pendingBatches: Array<{
        readonly pageId: string;
        readonly frameId: string;
        readonly generation: number;
        readonly question: ReturnType<typeof DocumentCosmetics>;
    }> = [];
    private pendingTimer: ReturnType<typeof setTimeout> | null = null;
    private pendingFlushing = false;
    private pendingDelay = PageCosmetics.firstRetryDelay;

    // #endregion

    // #region Constructors

    /** Runs the bridge in the pages `pages` shows in the window open over `session`. */
    public constructor(session: Session, pages: CosmeticPages) {
        super();
        this.session = session;
        PageCosmetics.windows.set(session, this);
        $effect(() => {
            const shell = session.shell;
            const shown = pages.livePageIds;
            const opened = new Set(
                [...session.state.pages.values()]
                    .filter((page) => page.workspaceId === session.workspaceId && page.phase.holdsEnginePage)
                    .map((page) => page.id),
            );
            if (shell) untrack(() => this.follow(shown, opened));
        });
        $effect(() => () => {
            for (const picker of this.pickers.values()) if (picker.active) picker.finish();
            for (const pageId of this.attached.keys()) this.forget(pageId);
            this.documentGenerations.clear();
            this.committedUrls.clear();
            this.stopPendingTimer();
            PageCosmetics.windows.delete(session);
        });
    }

    // #endregion

    // #region Actions - Lookup

    /** The bridge of the window open over `session`, once that window is built. */
    public static of(session: Session): PageCosmetics | undefined {
        return PageCosmetics.windows.get(session);
    }

    /** The picker running in the page `pageId` names, or null while none runs there. */
    public picker(pageId: string | null): ElementPicker | null {
        const picker = pageId ? this.pickers.get(pageId) : undefined;
        return picker?.active ? picker : null;
    }

    // #endregion

    // #region Actions - Pages

    /** Retains a page's registration and frames while the engine keeps it. */
    private follow(shown: ReadonlySet<string>, opened: ReadonlySet<string>): void {
        for (const pageId of this.attached.keys()) {
            if (!opened.has(pageId)) this.forget(pageId);
            const picker = this.pickers.get(pageId);
            if (this.shown.has(pageId) && !shown.has(pageId) && picker?.active) picker.finish();
        }
        this.shown = shown;
        for (const pageId of shown) {
            if (this.attached.has(pageId)) continue;
            const attachment = new AbortController();
            this.attached.set(pageId, attachment);
            void this.attach(pageId, attachment.signal, PageCosmetics.firstRetryDelay);
        }
    }

    private async attach(pageId: string, signal: AbortSignal, delay: number): Promise<void> {
        const shell = this.session.shell;
        if (!shell || signal.aborted) return;
        const added = await shell.installPageBridge(pageId, ContentBridge.cosmeticFilter).catch(() => false);
        if (added || signal.aborted) return;
        const stop = (): void => clearTimeout(timer);
        const timer = setTimeout(() => {
            signal.removeEventListener("abort", stop);
            if (!signal.aborted) void this.attach(pageId, signal, Math.min(PageCosmetics.maximumRetryDelay, delay * 2));
        }, delay);
        signal.addEventListener("abort", stop, { once: true });
    }

    private forget(pageId: string): void {
        this.attached.get(pageId)?.abort();
        this.attached.delete(pageId);
        this.cancelPendingQueries(pageId);
        this.documentGenerations.delete(pageId);
        this.committedUrls.delete(pageId);
        this.mainFrames.delete(pageId);
        this.pickers.delete(pageId);
    }

    private cancelPendingQueries(pageId: string): void {
        if (this.attached.has(pageId)) {
            this.documentGenerations.set(pageId, (this.documentGenerations.get(pageId) ?? 0) + 1);
        }
        for (let index = this.pendingBatches.length - 1; index >= 0; index--) {
            if (this.pendingBatches[index]?.pageId === pageId) this.pendingBatches.splice(index, 1);
        }
        if (this.pendingBatches.length === 0) this.stopPendingTimer();
    }

    private stopPendingTimer(): void {
        if (this.pendingTimer !== null) {
            clearTimeout(this.pendingTimer);
            this.pendingTimer = null;
        }
        this.pendingDelay = PageCosmetics.firstRetryDelay;
    }

    public override pageViewClosed(report: PageViewClosed): void {
        this.forget(report.pageId);
    }

    // #endregion

    // #region Actions - Picker

    /**
     * Starts the element picker in the top document of the page `pageId`
     * names, outlining what the person points at in Ohm's accent, as the
     * Mac's `pickElementToBlock` does, starting on the element the person
     * last right-clicked there when `fromContextMenu`. It can't start before
     * the document's bridge is installed.
     */
    public pick(pageId: string, fromContextMenu: boolean): void {
        if (!this.shown.has(pageId)) return;
        // A new interface can take over a page whose bridge is already running.
        const frameId = this.mainFrames.get(pageId) ?? "main";
        const accent = `#${brandTheme.accent.light.map((value) => value.toString(16).padStart(2, "0")).join("")}`;
        void this.session.shell?.beginElementPicker(pageId, frameId, accent, fromContextMenu).catch(() => undefined);
    }

    /** A new top document has no picker running. */
    public override pageNavigationCommitted(presentation: PageNavigationCommitted): void {
        this.committedUrls.set(presentation.pageId, presentation.url);
        // Same-document navigations (hash or pushState) also emit this event
        // without starting a new bridge; only cancel pending batches when
        // leaving web pages orbitgether (a new http/https document cancels on
        // its own fresh `first` message).
        if (!PageCosmetics.webAddress.test(presentation.url)) this.cancelPendingQueries(presentation.pageId);
        this.pickers.get(presentation.pageId)?.end();
    }

    public override pageRendererGone(report: PageRendererGone): void {
        this.cancelPendingQueries(report.pageId);
        this.committedUrls.delete(report.pageId);
        this.mainFrames.delete(report.pageId);
        this.pickers.get(report.pageId)?.end();
    }

    // #endregion

    // #region Actions - Messages

    /** Answers one message from the bridge in one of a shown page's documents. */
    public override contentMessagePosted(presentation: ContentMessagePosted): void {
        if (presentation.handler !== ContentBridge.cosmeticFilter.handlerName) return;
        if (!this.attached.has(presentation.pageId)) return;
        const page = this.session.core.state.pages.get(presentation.pageId);
        const site = this.committedUrls.get(presentation.pageId) ?? page?.live.url;
        const message = this.read(presentation.body);
        if (!page || !site || typeof message?.url !== "string") return;
        const first = message.first === true;
        if (!PageCosmetics.webAddress.test(site)) {
            if (first && !presentation.frame.isMainFrame && this.committedUrls.has(page.id)) {
                void this.session.shell
                    ?.applyPageCosmetics(page.id, presentation.frame.id, {
                        blocks: false,
                        style: "",
                        procedural: [],
                        collapse: [],
                        pending: false,
                    })
                    .catch(() => undefined);
            }
            return;
        }
        const { frame } = presentation;
        const shell = this.session.shell;
        if (frame.isMainFrame && shell) {
            this.mainFrames.set(page.id, frame.id);
            const picker = this.pickerOf(shell, page.id, frame.id);
            if (first && message.retry !== true) {
                this.cancelPendingQueries(page.id);
                picker.end();
            }
            if (message.picker) {
                picker.apply(message.picker, frame.id);
                if (picker.active && !this.shown.has(page.id)) picker.finish();
                return;
            }
            if (typeof message.block === "string") {
                if (picker.active)
                    void this.session.core
                        .send(BlockElement({ pageUrl: site, selector: message.block }))
                        .catch(() => picker.refuse());
                return;
            }
            if (typeof message.unblock === "string") {
                if (picker.active)
                    void this.session.core.sendQuietly(UnblockElement({ pageUrl: site, selector: message.unblock }));
                return;
            }
        }
        const generation = this.documentGenerations.get(page.id) ?? 0;
        const question = DocumentCosmetics({
            spaceId: page.spaceId,
            siteUrl: site,
            documentUrl: message.url,
            first,
            classes: this.strings(message.classes),
            ids: this.strings(message.ids),
            resources: this.resources(message.resources),
        });
        void this.session.core.query(question).then(
            (answer) => this.handleAnswer(page.id, frame.id, generation, question, answer, first),
            () => undefined,
        );
    }

    /**
     * Sends a document its answer, or queues a later batch when the filter is
     * still compiling. A single window-wide backoff probe checks when the
     * filter finishes compiling and flushes all queued batches once, keeping
     * the four-field payload `DesktopHost::ApplyPageCosmetics` expects without
     * running per-frame retry loops for replaced subframes.
     */
    private handleAnswer(
        pageId: string,
        frameId: string,
        generation: number,
        question: ReturnType<typeof DocumentCosmetics>,
        answer: CosmeticFilters,
        first: boolean,
    ): void {
        if (!this.attached.has(pageId) || (this.documentGenerations.get(pageId) ?? 0) !== generation) return;
        if (answer.pending) {
            if (!first) this.queuePending(pageId, frameId, generation, question);
            return;
        }
        const empty = answer.style.length === 0 && answer.procedural.length === 0 && answer.collapse.length === 0;
        if (answer.blocks && empty && !first) return;
        void this.session.shell?.applyPageCosmetics(pageId, frameId, answer).catch(() => undefined);
    }

    private queuePending(
        pageId: string,
        frameId: string,
        generation: number,
        question: ReturnType<typeof DocumentCosmetics>,
    ): void {
        // Keep each batch at its original size rather than merging across batches,
        // so flushing never produces a reply past the host's 4 MiB limit.
        this.pendingBatches.push({ pageId, frameId, generation, question });
        this.schedulePendingProbe();
    }

    private schedulePendingProbe(): void {
        if (this.pendingFlushing || this.pendingTimer !== null || this.pendingBatches.length === 0) return;
        const delay = this.pendingDelay;
        this.pendingDelay = Math.min(PageCosmetics.maximumRetryDelay, delay * 2);
        this.pendingTimer = setTimeout(() => {
            this.pendingTimer = null;
            void this.flushPending();
        }, delay);
    }

    private async flushPending(): Promise<void> {
        if (this.pendingFlushing) return;
        this.pendingFlushing = true;
        try {
            while (this.pendingBatches.length > 0) {
                const probe = this.pendingBatches[0];
                if (!probe) break;
                if (
                    !this.attached.has(probe.pageId) ||
                    (this.documentGenerations.get(probe.pageId) ?? 0) !== probe.generation
                ) {
                    this.pendingBatches.shift();
                    continue;
                }
                let probeAnswer: CosmeticFilters;
                try {
                    probeAnswer = await this.session.core.query(probe.question);
                } catch {
                    return;
                }
                if (probeAnswer.pending) return;
                // A site where blocking was turned off answers `blocks: false`
                // even while the shared filter is still compiling; deliver it
                // to that frame alone and keep probing the remaining queue.
                if (!probeAnswer.blocks) {
                    const index = this.pendingBatches.indexOf(probe);
                    if (index !== -1) this.pendingBatches.splice(index, 1);
                    this.handleAnswer(
                        probe.pageId,
                        probe.frameId,
                        probe.generation,
                        probe.question,
                        probeAnswer,
                        false,
                    );
                    continue;
                }
                this.pendingDelay = PageCosmetics.firstRetryDelay;
                const drained = this.pendingBatches.splice(0, this.pendingBatches.length);
                for (const entry of drained) {
                    if (
                        !this.attached.has(entry.pageId) ||
                        (this.documentGenerations.get(entry.pageId) ?? 0) !== entry.generation
                    )
                        continue;
                    if (entry === probe) {
                        this.handleAnswer(
                            entry.pageId,
                            entry.frameId,
                            entry.generation,
                            entry.question,
                            probeAnswer,
                            false,
                        );
                        continue;
                    }
                    void this.session.core.query(entry.question).then(
                        (answer) =>
                            this.handleAnswer(
                                entry.pageId,
                                entry.frameId,
                                entry.generation,
                                entry.question,
                                answer,
                                false,
                            ),
                        () => undefined,
                    );
                }
                return;
            }
            this.stopPendingTimer();
        } finally {
            this.pendingFlushing = false;
            if (this.pendingBatches.length > 0) this.schedulePendingProbe();
        }
    }

    // #endregion

    // #region Actions - Reading

    /** The bridge's message in `body`, or null where it isn't one. */
    private read(body: string): CosmeticMessage | null {
        try {
            const parsed: unknown = JSON.parse(body);
            return parsed !== null && typeof parsed === "object" ? (parsed as CosmeticMessage) : null;
        } catch {
            return null;
        }
    }

    private strings(values: readonly unknown[] | undefined): string[] {
        return Array.isArray(values) ? values.filter((value): value is string => typeof value === "string") : [];
    }

    private resources(values: readonly ReportedResource[] | undefined): PageResource[] {
        if (!Array.isArray(values)) return [];
        return values.flatMap((resource) => {
            const kind = PageResourceKind.named(resource.kind ?? null);
            return kind && typeof resource.url === "string" ? [{ kind, url: resource.url }] : [];
        });
    }

    /** The picker of the page `pageId` names, made for its top document `frameId` when it has none yet. */
    private pickerOf(shell: ShellTransport, pageId: string, frameId: string): ElementPicker {
        const known = this.pickers.get(pageId);
        if (known) return known;
        const picker = new ElementPicker(shell, pageId, frameId);
        this.pickers.set(pageId, picker);
        return picker;
    }

    // #endregion
}
