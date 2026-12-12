import { untrack } from "svelte";

import { type DownloadState, WindowChromeLabel } from "@ohm/contracts";

import { Timed } from "../animation/Timed";
import type { Downloads } from "../Downloads.svelte";
import type { UtilityPresentation } from "../utilities/UtilityPresentation.svelte";
import { WindowNotices } from "../WindowNotices";
import type { FlightPath } from "./FlyingFileModel.svelte";

// #region Types

/** Reactive inputs supplied to the window's download feedback layer. */
export interface DownloadFlightsSource {
    readonly downloads: readonly DownloadState[];
    readonly profileId: string | null;
    readonly shows: boolean;
    readonly utilities: UtilityPresentation | null;
    readonly completionProfileId: string | null;
    readonly files: Downloads | null;
}

/** One active file flying along an arc. */
export interface DownloadFlight {
    readonly id: string;
    readonly path: FlightPath;
}

// #endregion

/**
 * Watches newly created downloads in the active window and dispatches either a
 * flying-file arc toward the Common Lists button or a "Download started" status
 * notice when the button is hidden or Reduce Motion is enabled.
 */
export class DownloadFlightsModel {
    // #region Static Variables

    /** `BrowserDownloadFeedbackEvent.maximumVisible`: at most this many flights at once. */
    private static readonly maximumVisible = 3;

    /** Slack before window open to accommodate clock skew between core and window. */
    private static readonly startedSlackMs = 2000;

    // #endregion

    // #region Variables

    private readonly source: DownloadFlightsSource;
    private readonly opened: number;
    private seen: Map<string, boolean> | null;
    private completionKey: string | null = null;

    /** The files currently flying toward the control. */
    public flights = $state.raw<readonly DownloadFlight[]>([]);

    /** The records we are watching, with progress reports coalesced by identity and phase. */
    private readonly downloadChanges = $derived.by(() =>
        this.source.downloads.map((download) => `${download.id}:${download.phase.isComplete}`).join(),
    );

    private readonly completionProfile = $derived.by(() => this.source.completionProfileId);

    /** One live-region update for each batch of flights. */
    public announcement = $state(0);

    public readonly startedLabel = WindowChromeLabel.downloadStarted.text;

    // #endregion

    // #region Constructors

    /** Begins watching download arrivals for `source`. */
    public constructor(source: DownloadFlightsSource) {
        this.source = source;
        // Only downloads created after the window opened trigger feedback.
        this.opened = Date.now();
        this.seen = null;

        $effect(() => this.observeDownloads());
        $effect(() => {
            void this.completionProfile;
            return () => this.clearCompletion();
        });
        $effect(() => {
            if (Timed.reducesMotion()) untrack(() => (this.flights = []));
        });
    }

    // #endregion

    // #region Actions - Flights

    /** Removes a completed flight once its flying icon lands. */
    public land(id: string): void {
        this.flights = this.flights.filter((flight) => flight.id !== id);
        if (this.pathFor()) this.source.utilities?.recordDownloadArrival();
    }

    private observeDownloads(): void {
        void this.downloadChanges;
        untrack(() => {
            const downloads = this.source.downloads;
            const before = this.seen;
            this.seen = new Map(downloads.map((download) => [download.id, download.phase.isComplete]));
            if (!before) return;

            const recent = downloads.filter(
                (download) =>
                    download.profileId === this.source.profileId &&
                    download.createdAt.getTime() >= this.opened - DownloadFlightsModel.startedSlackMs,
            );
            if (this.source.shows && document.hasFocus())
                this.showArrivals(recent.filter((download) => !before.has(download.id)));
            const finished = recent.find((download) => download.phase.isComplete && before.get(download.id) !== true);
            if (finished) this.showCompletion(finished);
        });
    }

    private showArrivals(arrived: readonly DownloadState[]): void {
        if (!arrived.length) return;
        const path = this.pathFor();
        if (!path) {
            WindowNotices.shared.post({ message: this.startedLabel, symbol: "arrow.down.circle" });
            return;
        }
        this.announcement++;
        this.flights = [...this.flights, ...arrived.map((download) => ({ id: download.id, path }))].slice(
            -DownloadFlightsModel.maximumVisible,
        );
    }

    private showCompletion(download: DownloadState): void {
        if (download.profileId !== this.source.completionProfileId) return;
        const { files } = this.source;
        this.completionKey = download.id;
        WindowNotices.shared.post({
            key: download.id,
            message: WindowChromeLabel.downloadFinished.text.replace("{0}", () => download.filename),
            symbol: "checkmark.circle.fill",
            action:
                files && download.destination
                    ? {
                          title: WindowChromeLabel.openFinishedDownload.text,
                          perform: () => {
                              if (download.profileId === this.source.completionProfileId) files.openFile(download.id);
                          },
                      }
                    : undefined,
        });
    }

    private clearCompletion(): void {
        if (this.completionKey) WindowNotices.shared.dismiss(this.completionKey);
        this.completionKey = null;
    }

    /** The Mac targets the actual Common Lists control when the drawer is on screen. */
    private pathFor(): FlightPath | null {
        if (Timed.reducesMotion()) return null;
        const trigger = this.source.utilities?.triggerButton;
        if (!trigger?.isConnected || trigger.closest("[inert]") || !trigger.checkVisibility()) return null;
        const button = trigger.getBoundingClientRect();
        const card = document
            .querySelector<HTMLElement>(".space-content-page.live .page-column.focused")
            ?.getBoundingClientRect();
        if (!card || !button.width || !button.height) return null;
        const x = button.left + button.width / 2;
        const y = button.top + button.height / 2;
        if (x < 0 || x > innerWidth || y < 0 || y > innerHeight) return null;
        if (!trigger.contains(document.elementFromPoint(x, y))) return null;
        return {
            from: { x: card.left + card.width / 2, y: card.top + card.height / 2 },
            to: { x, y },
            top: 0,
        };
    }

    // #endregion
}
