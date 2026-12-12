import type { DownloadRowPresentation, DownloadState } from "@ohm/contracts";

import type { DownloadRowMenus } from "./DownloadRowMenus";
import type { DownloadRowWidth } from "./DownloadRowWidth.svelte";

/**
 * One download row in the Downloads list, matching the Mac's
 * `BrowserUtilityDownloadRow` and `BrowserDownloadRowPresentation`: lays the
 * core's presentation out inline or stacked by the row's width, and asks the
 * core for its menus and its buttons' choices (`DownloadRowMenus`).
 */
export class DownloadRowModel {
    // #region Variables

    public readonly presentation: DownloadRowPresentation;
    private readonly menus: DownloadRowMenus;
    private readonly width: DownloadRowWidth;

    public get download(): DownloadState {
        return this.presentation.download;
    }

    public get needsAttention(): boolean {
        return this.download.phase.needsAttention;
    }

    public get canOpenPrimary(): boolean {
        return this.presentation.primaryDestination !== null;
    }

    public get isInline(): boolean {
        return this.presentation.allowsInlineLayout && this.width.isWide;
    }

    public get detailsClass(): string {
        if (this.isInline) return "download-details inline";
        return this.presentation.secondaryText !== null ? "download-details stacked" : "download-details single";
    }

    public get primaryTextClass(): string | undefined {
        return this.presentation.primaryNeedsAttention ? "download-danger" : undefined;
    }

    public get secondaryTextClass(): string | undefined {
        return this.presentation.secondaryNeedsAttention ? "download-danger" : undefined;
    }

    public get phaseToneColor(): string | undefined {
        const tone = this.presentation.phaseTone;
        return tone ? `var(--status-${tone.name}, var(--fg-secondary))` : undefined;
    }

    public get progress(): number | null {
        return this.download.telemetry.totalBytes === null ? null : this.download.progress;
    }

    public get showsProgressRing(): boolean {
        return this.presentation.phaseSymbol === null && this.download.phase.isTransferring;
    }

    public get showsFileIcon(): boolean {
        return this.presentation.phaseSymbol === null && !this.download.phase.isTransferring;
    }

    public get showsFinishedMenuButton(): boolean {
        return (
            this.presentation.primaryAction.opensDestinations &&
            this.presentation.directFinishedDestination === null &&
            this.presentation.finishedDestinations.length > 0
        );
    }

    public get showsPrimaryActionButton(): boolean {
        return !this.presentation.primaryAction.opensDestinations;
    }

    // #endregion

    // #region Constructors

    public constructor(presentation: DownloadRowPresentation, menus: DownloadRowMenus, width: DownloadRowWidth) {
        this.presentation = presentation;
        this.menus = menus;
        this.width = width;
    }

    // #endregion

    // #region Actions - Commands

    public openPrimary(): void {
        const destination = this.presentation.primaryDestination;
        if (destination) this.menus.take(this.download, destination);
    }

    public runSecondaryAction(): void {
        const action = this.presentation.secondaryAction;
        if (action) this.menus.perform(this.download, action);
    }

    public runPrimaryAction(): void {
        this.menus.perform(this.download, this.presentation.primaryAction);
    }

    public openDirectDestination(): void {
        const destination = this.presentation.directFinishedDestination;
        if (destination) this.menus.take(this.download, destination);
    }

    public openFinishedMenu(event: MouseEvent & { currentTarget: HTMLButtonElement }): void {
        this.menus.openFileMenu(event.currentTarget, this.download);
    }

    public openContextMenu(event: MouseEvent): void {
        this.menus.openRowMenu(event, this.download);
    }

    // #endregion
}
