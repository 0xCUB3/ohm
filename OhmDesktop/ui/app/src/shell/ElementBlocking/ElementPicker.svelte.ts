import type { ShellTransport } from "@ohm/core-client";

import { ElementPickerCommand } from "./ElementPickerCommand";

// #region Types

/** What the page's cosmetic bridge reports of the picker running in it. */
export interface ElementPickerReport {
    readonly active?: boolean;
    readonly selector?: string | null;
    readonly canWiden?: boolean;
    readonly canNarrow?: boolean;
}

// #endregion

/**
 * The element picker of one page, as the Mac's `BrowserElementPicker` keeps
 * it: whether it runs, the selector of what the person picked, which
 * blocking it keeps, and whether the pick can widen to the element around it
 * or narrow back to the one inside. The bar's commands go to the picker in
 * the page's top document.
 */
export class ElementPicker {
    // #region Variables

    private readonly shell: ShellTransport;
    private readonly pageId: string;
    /** The top document the picker runs in, which its bar's commands go to. */
    private frameId: string;

    /** Whether the picker runs. */
    public active = $state(false);
    /** The selector of what the person picked; null until they pick. */
    public selector = $state<string | null>(null);
    public canWiden = $state(false);
    public canNarrow = $state(false);

    /** What the bar says before the person picks, as the Mac's bar says it on a computer. */
    public readonly hint = "Click what you want to block";

    // #endregion

    // #region Constructors

    public constructor(shell: ShellTransport, pageId: string, frameId: string) {
        this.shell = shell;
        this.pageId = pageId;
        this.frameId = frameId;
    }

    // #endregion

    // #region Actions - Commands

    public widen(): void {
        this.send(ElementPickerCommand.wider);
    }

    public narrow(): void {
        this.send(ElementPickerCommand.narrower);
    }

    /** Blocks what the person picked on the page's site from now on. */
    public block(): void {
        if (this.selector) this.send(ElementPickerCommand.block);
    }

    /** Asks the document to stop, keeping its controls until the bridge confirms. */
    public cancel(): void {
        this.send(ElementPickerCommand.cancel);
    }

    private send(command: ElementPickerCommand): void {
        void this.shell.commandElementPicker(this.pageId, this.frameId, command.name).catch(() => undefined);
    }

    // #endregion

    // #region Mutators

    /** What the bridge in the top document `frameId` names reports, `report`, read once here. */
    public apply(report: ElementPickerReport, frameId: string): void {
        if (report.active !== true) {
            this.end();
            return;
        }
        this.frameId = frameId;
        this.active = true;
        this.selector = typeof report.selector === "string" ? report.selector : null;
        this.canWiden = report.canWiden === true;
        this.canNarrow = report.canNarrow === true;
    }

    /** The picker stopped, or its document went away. */
    public end(): void {
        this.active = false;
        this.selector = null;
        this.canWiden = false;
        this.canNarrow = false;
    }

    // #endregion
}
