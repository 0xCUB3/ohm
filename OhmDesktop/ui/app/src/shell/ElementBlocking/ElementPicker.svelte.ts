import type { ShellTransport } from "@ohm/core-client";

import { ElementPickerCommand } from "./ElementPickerCommand";

// #region Types

/** What the page's cosmetic bridge reports of the picker running in it. */
export interface ElementPickerReport {
    readonly active?: boolean;
    readonly hidden?: number;
    readonly canRedo?: boolean;
}

// #endregion

/**
 * The element picker of one page, as the Mac's `BrowserElementPicker` keeps
 * it: whether it runs, and what the person hid with it that can be undone or
 * redone. The person clicks what to hide in the page itself; the bar's
 * commands go to the picker in the page's top document.
 */
export class ElementPicker {
    // #region Variables

    private readonly shell: ShellTransport;
    private readonly pageId: string;
    /** The top document the picker runs in, which its bar's commands go to. */
    private frameId: string;

    /** Whether the picker runs. */
    public active = $state(false);
    /** How many things the person hid since the picker started. */
    public hiddenCount = $state(0);
    public canRedo = $state(false);
    /** The core could not keep the last thing the person hid, which shows again. */
    public couldNotHide = $state(false);

    public readonly canUndo = $derived(this.hiddenCount > 0);

    /** What the bar is called, or how much the person hid. */
    public readonly title = $derived.by(() => {
        if (this.couldNotHide) return "Couldn’t hide that";
        if (this.hiddenCount === 0) return "Hide Elements";
        return this.hiddenCount === 1 ? "1 item hidden" : `${this.hiddenCount} items hidden`;
    });

    /** What the bar says to do, as the Mac's bar says it. */
    public readonly hint = "Click to hide. Drag to select more.";

    // #endregion

    // #region Constructors

    public constructor(shell: ShellTransport, pageId: string, frameId: string) {
        this.shell = shell;
        this.pageId = pageId;
        this.frameId = frameId;
    }

    // #endregion

    // #region Actions - Commands

    public undo(): void {
        if (this.canUndo) this.send(ElementPickerCommand.undo);
    }

    public redo(): void {
        if (this.canRedo) this.send(ElementPickerCommand.redo);
    }

    /** Shows the last thing hidden again, whose rule the core refused. */
    public refuse(): void {
        this.couldNotHide = true;
        this.send(ElementPickerCommand.refuse);
    }

    /** Stops, showing everything hidden since the picker started again. */
    public revert(): void {
        this.send(ElementPickerCommand.cancel);
    }

    /** Asks the document to stop, keeping its controls until the bridge confirms. */
    public finish(): void {
        this.send(ElementPickerCommand.done);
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
        const hidden = typeof report.hidden === "number" ? report.hidden : 0;
        if (hidden > this.hiddenCount) this.couldNotHide = false;
        this.frameId = frameId;
        this.active = true;
        this.hiddenCount = hidden;
        this.canRedo = report.canRedo === true;
    }

    /** The picker stopped, or its document went away. */
    public end(): void {
        this.active = false;
        this.hiddenCount = 0;
        this.canRedo = false;
        this.couldNotHide = false;
    }

    // #endregion
}
