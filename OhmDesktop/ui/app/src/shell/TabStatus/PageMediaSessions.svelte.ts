import { SvelteMap } from "svelte/reactivity";

import {
    ActivateMediaSession,
    type AudioSpectrumChanged,
    type BrandColor,
    EnginePresentationResponder,
    MediaPlayback,
    MediaPlaybackState,
    type MediaSessionAction,
    type MediaSessionChanged,
    MediaSessionDisposition,
    type MediaSessionEventDecision,
    MediaSessionReport,
    MuteMediaSession,
    ObserveAudioSpectrum,
    type PageLoadingChanged,
    type PageNavigationCommitted,
    type PageNavigationStarted,
    type PageRendererGone,
    type PageState,
    type PageThemeChanged,
    type PageViewClosed,
    PerformMediaAction,
} from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

// #region Types

/** The engine's audio state for the document, even if it offers no transport controls. */
export interface PageAudio {
    readonly document: string;
    readonly playback: MediaPlaybackState;
    readonly audible: boolean;
    readonly muted: boolean;
}

/** The media session a page publishes now, as the core's `MediaSessionReport` accepted it. */
export interface PageMediaSession extends PageAudio {
    readonly title: string | null;
    readonly artist: string | null;
    readonly album: string | null;
    readonly artwork: Uint8Array | null;
    readonly actions: readonly MediaSessionAction[];
    readonly ordinal: bigint;
    readonly dismissed: boolean;
}

/** The document identity Ohm issued for what a page shows now, and the address it committed. */
interface IssuedDocument {
    readonly document: string;
    readonly location: string | null;
}

/** Hears the engine's measure of a page's sound, a level from 0 to 255 per band, lowest first. */
export type SpectrumListener = (bands: Uint8Array) => void;

// #endregion

/**
 * Each of the window's pages' media sessions, as the Mac's
 * `BrowserMediaSessionStore`, `BrowserMediaSessionPageCoordinator` and
 * `BrowserAudioSpectrumFeed` keep them: Ohm issues a document identity when
 * a page commits a navigation and asks the engine to report that document's
 * session (`ActivateMediaSession`); the core's `MediaSessionReport` decides
 * which reports publish, clear or retire it. Muting and measuring the sound
 * are asked of the page's engine directly.
 */
export class PageMediaSessions extends EnginePresentationResponder<OhmKernel> {
    // #region Static Variables

    /** The media sessions of the window's pages. */
    public static readonly shared = new PageMediaSessions();

    /** The longest document identity and committed address the Mac's decoder accepts. */
    private static readonly maximumDocumentLength = 128;
    private static readonly maximumLocationLength = 4096;

    /** How each playback the engine reports reads as the core's playback state. */
    private static readonly playbackStates: Readonly<Record<MediaPlayback, MediaPlaybackState>> = {
        [MediaPlayback.None]: MediaPlaybackState.None,
        [MediaPlayback.Playing]: MediaPlaybackState.Playing,
        [MediaPlayback.Paused]: MediaPlaybackState.Paused,
    };

    // #endregion

    // #region Variables

    private readonly sessions = new SvelteMap<string, PageMediaSession>();
    private readonly audioStates = new SvelteMap<string, PageAudio>();
    private readonly themes = new SvelteMap<string, BrandColor | null>();
    private readonly documents = new Map<string, IssuedDocument>();
    private readonly pageSequences = new Map<string, bigint>();
    private readonly lastSequences = new Map<string, bigint>();
    private readonly sequenceOrder: string[] = [];
    private readonly retired = new Set<string>();
    private readonly ordinals = new Map<string, bigint>();
    private readonly dismissed = new Set<string>();
    private queue: Promise<void> = Promise.resolve();
    private readonly spectrumListeners = new Map<string, Set<SpectrumListener>>();
    private nextOrdinal = 1n;

    // #endregion

    // #region Actions - Reading

    /** The media session the page publishes now, or null. */
    public session(pageId: string | null): PageMediaSession | null {
        return pageId ? (this.sessions.get(pageId) ?? null) : null;
    }

    /** The state the tab badge reads, independent of Now Playing's transport controls. */
    public audio(pageId: string): PageAudio | null {
        return this.audioStates.get(pageId) ?? null;
    }

    /** The colour the page's document declared for itself, or null. */
    public theme(pageId: string | null): BrandColor | null {
        return pageId ? (this.themes.get(pageId) ?? null) : null;
    }

    // #endregion

    // #region Actions - Page

    /** Mutes or unmutes the sound the page plays while its session is still the document's. */
    public setMuted(core: OhmKernel, pageId: string, muted: boolean): void {
        const audio = this.audioStates.get(pageId);
        if (!audio || this.documents.get(pageId)?.document !== audio.document) return;
        void core.request(MuteMediaSession({ pageId, document: audio.document, muted })).catch(() => false);
    }

    /** Sends a transport action to the same document that offered it. */
    public perform(core: OhmKernel, pageId: string, document: string, action: MediaSessionAction): void {
        const session = this.sessions.get(pageId);
        if (session?.document !== document || !session.actions.includes(action)) return;
        void core.request(PerformMediaAction({ pageId, document, action })).catch(() => false);
    }

    /** Withholds the card until the report arbitration sees a fresh play. */
    public dismiss(pageId: string, document: string): void {
        const session = this.sessions.get(pageId);
        if (session?.document !== document) return;
        this.dismissed.add(this.identity(pageId, document));
        this.sessions.set(pageId, { ...session, dismissed: true });
    }

    /**
     * Hears the engine's measure of the page's sound until the answer is
     * called. The first listener asks the engine to measure and the last one
     * gone asks it to stop, so a page nobody shows bars for costs nothing.
     */
    public listen(core: OhmKernel, pageId: string, listener: SpectrumListener): () => void {
        const listeners = this.spectrumListeners.get(pageId) ?? new Set<SpectrumListener>();
        this.spectrumListeners.set(pageId, listeners);
        listeners.add(listener);
        if (listeners.size === 1)
            void core.request(ObserveAudioSpectrum({ pageId, observed: true })).catch(() => false);
        return () => {
            if (!listeners.delete(listener) || listeners.size > 0) return;
            this.spectrumListeners.delete(pageId);
            void core.request(ObserveAudioSpectrum({ pageId, observed: false })).catch(() => false);
        };
    }

    /** Starts observing this workspace's pages and forgets only pages that left the live read model. */
    public follow(core: OhmKernel, workspaceId: string, pages: readonly PageState[]): void {
        const live = new Set(pages.map((page) => page.id));
        for (const page of pages) {
            if (page.workspaceId === workspaceId && page.live.url && !this.documents.has(page.id))
                this.issue(core, page.id, page.live.url);
        }
        for (const pageId of [...this.documents.keys(), ...this.sessions.keys(), ...this.themes.keys()]) {
            if (!live.has(pageId)) this.forget(pageId);
        }
    }

    // #endregion

    // #region Actions - Engine reports

    public override pageNavigationStarted(report: PageNavigationStarted): void {
        this.invalidate(report.pageId);
        this.themes.delete(report.pageId);
    }

    public override pageNavigationCommitted(report: PageNavigationCommitted, core: OhmKernel): void {
        this.issue(core, report.pageId, report.url);
    }

    /** A finished load asks for the document's state again, as the Mac's `didFinishNavigation` does. */
    public override pageLoadingChanged(report: PageLoadingChanged, core: OhmKernel): void {
        const issued = this.documents.get(report.pageId);
        if (report.isLoading || !issued) return;
        void core
            .request(ActivateMediaSession({ pageId: report.pageId, document: issued.document }))
            .catch(() => false);
    }

    public override pageRendererGone(report: PageRendererGone): void {
        this.invalidate(report.pageId);
    }

    public override pageViewClosed(report: PageViewClosed): void {
        this.forget(report.pageId);
    }

    public override pageThemeChanged(report: PageThemeChanged): void {
        this.themes.set(report.pageId, report.color);
    }

    public override audioSpectrumChanged(report: AudioSpectrumChanged): void {
        for (const listener of this.spectrumListeners.get(report.pageId) ?? []) listener(report.bands);
    }

    public override mediaSessionChanged(report: MediaSessionChanged, core: OhmKernel): void {
        this.queue = this.queue.then(() => this.receive(core, report)).catch(() => undefined);
    }

    // #endregion

    // #region Actions - Arbitration

    private issue(core: OhmKernel, pageId: string, location: string | null): void {
        const document = crypto.randomUUID();
        this.documents.set(pageId, { document, location });
        void core.request(ActivateMediaSession({ pageId, document })).catch(() => false);
    }

    private invalidate(pageId: string): void {
        const issued = this.documents.get(pageId);
        if (issued) {
            this.retire(this.identity(pageId, issued.document));
            this.documents.delete(pageId);
        }
        this.sessions.delete(pageId);
        this.audioStates.delete(pageId);
    }

    private forget(pageId: string): void {
        this.invalidate(pageId);
        this.pageSequences.delete(pageId);
        this.themes.delete(pageId);
        this.spectrumListeners.delete(pageId);
    }

    /** Asks the core what a report does, then publishes, clears or retires the page's session as it says. */
    private async receive(core: OhmKernel, report: MediaSessionChanged): Promise<void> {
        const issued = this.documents.get(report.pageId);
        if (!issued || !report.document) return;
        if (report.document.length > PageMediaSessions.maximumDocumentLength) return;
        if (report.location.length > PageMediaSessions.maximumLocationLength) return;
        if (issued.location !== null && report.location !== issued.location) return;
        const key = this.identity(report.pageId, report.document);
        const playback = PageMediaSessions.playbackStates[report.playback];
        const shown = this.sessions.get(report.pageId);
        const sequence = report.sequence < 0n ? 0n : report.sequence;
        if (sequence <= (this.pageSequences.get(report.pageId) ?? 0n)) return;
        // Every saved window receives reports for the shared engine pages.
        // A window opening later can ask an already observed page for its session.
        const previousKey = this.identity(report.pageId, issued.document);
        const decision = await core
            .query(
                MediaSessionReport({
                    event: {
                        sequence,
                        isInvalidated: false,
                        hasActiveSession: report.active,
                        playback,
                        isMuted: report.muted,
                        actions: report.actions,
                    },
                    identity: {
                        isRetired: this.retired.has(key),
                        lastSequence: this.lastSequences.get(key) ?? null,
                        ordinal: this.ordinals.get(key) ?? this.ordinals.get(previousKey) ?? null,
                        isDismissed: this.dismissed.has(key) || this.dismissed.has(previousKey),
                        previousPlayback: shown?.playback ?? null,
                    },
                    retainedIdentities: this.lastSequences.size,
                    nextOrdinal: this.nextOrdinal,
                }),
            )
            .catch(() => null);
        // The page may have moved on while the core answered.
        if (!decision?.accepted || this.documents.get(report.pageId) !== issued) return;
        this.pageSequences.set(report.pageId, sequence);
        if (report.document !== issued.document) {
            this.documents.set(report.pageId, { document: report.document, location: issued.location });
            if (this.dismissed.delete(previousKey)) this.dismissed.add(key);
            this.ordinals.delete(previousKey);
        }
        this.record(key, sequence, decision);
        if (decision.disposition === MediaSessionDisposition.Retire) this.retire(key);
        const audio: PageAudio = { document: report.document, playback, audible: report.audible, muted: report.muted };
        if (report.active || report.audible || report.muted) this.audioStates.set(report.pageId, audio);
        else this.audioStates.delete(report.pageId);
        if (decision.disposition !== MediaSessionDisposition.Publish || decision.ordinal === null) {
            this.sessions.delete(report.pageId);
            return;
        }
        this.ordinals.set(key, decision.ordinal);
        this.nextOrdinal = decision.nextOrdinal;
        if (decision.clearsDismissal) this.dismissed.delete(key);
        this.sessions.set(report.pageId, {
            ...audio,
            title: report.title,
            artist: report.artist,
            album: report.album,
            artwork: report.artwork,
            actions: report.actions,
            ordinal: decision.ordinal,
            dismissed: this.dismissed.has(key),
        });
    }

    private identity(pageId: string, document: string): string {
        return `${pageId}|${document}`;
    }

    private retire(key: string): void {
        this.ordinals.delete(key);
        this.dismissed.delete(key);
        if (this.lastSequences.has(key)) this.retired.add(key);
    }

    /** Remembers the identity's latest sequence, letting the oldest go as the core says. */
    private record(key: string, sequence: bigint, decision: MediaSessionEventDecision): void {
        if (!this.lastSequences.has(key)) this.sequenceOrder.push(key);
        this.lastSequences.set(key, sequence);
        const evicted = Math.min(decision.evictOldest, Math.max(this.sequenceOrder.length - 1, 0));
        for (const expired of this.sequenceOrder.splice(0, Math.max(evicted, 0))) {
            this.lastSequences.delete(expired);
            this.retired.delete(expired);
            if (![...this.sessions].some(([pageId, session]) => this.identity(pageId, session.document) === expired)) {
                this.ordinals.delete(expired);
                this.dismissed.delete(expired);
            }
        }
    }

    // #endregion
}
