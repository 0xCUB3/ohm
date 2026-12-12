import { SvelteSet } from "svelte/reactivity";

import { DataErased, type EngineCommand, PageClosed } from "@ohm/contracts";
import type { EngineBindingHandler, RegisteredEngine } from "@ohm/core-client";

import { ComparisonGuestCommands } from "./ComparisonGuestCommands";
import { ComparisonGuestEvent, type HeardGuestEvent } from "./ComparisonGuestEvent";

// #region Types

/** The isolated Mac comparison host's side of the page: what it takes from the interface, and how it calls back. */
interface ComparisonWindow extends Window {
    chrome: { send(name: string, args: string[]): void };
    ohmComparisonEvent?: (page: string, event: string, value: string, title: string, sameDocument: boolean) => void;
}

// #endregion

/**
 * The isolated Mac comparison host owns a Chromium WebContents for each core
 * page: this engine binding hands it the core's commands, and reports what it
 * tells of each guest page back to the core.
 */
export class ComparisonGuests implements EngineBindingHandler {
    // #region Static Variables

    /** The host's message that carries every command for a guest. */
    private static readonly message = "ohmComparisonGuest";

    // #endregion

    // #region Variables

    /** The pages whose guests have committed a document. */
    public readonly committed: SvelteSet<string>;

    /** The pages whose guests have painted. */
    public readonly painted: SvelteSet<string>;

    /** The surface the host draws each page's guest on. */
    public readonly surfaces: Map<string, string>;

    private readonly window: ComparisonWindow;
    private readonly commands: ComparisonGuestCommands;
    private readonly escape: Map<string, () => void>;
    private readonly erasures: Map<string, RegisteredEngine>;
    private readonly pages: Map<string, RegisteredEngine>;

    // #endregion

    // #region Constructors

    /** Hears what the comparison host tells of its guests. */
    public constructor() {
        this.committed = new SvelteSet();
        this.painted = new SvelteSet();
        this.surfaces = new Map();
        this.window = window as unknown as ComparisonWindow;
        this.commands = new ComparisonGuestCommands(this);
        this.escape = new Map();
        this.erasures = new Map();
        this.pages = new Map();
        this.window.ohmComparisonEvent = (pageId, event, value, title, sameDocument): void =>
            this.heard(event, { pageId, value, title, sameDocument });
    }

    // #endregion

    // #region Actions - Commands

    /** Hands the host what the core asks of a page. */
    public run(command: EngineCommand, engine: RegisteredEngine): void {
        this.commands.perform(command, engine);
    }

    /** Asks the host for something of its guests: what to do, then what it does it to. */
    public send(...args: string[]): void {
        this.window.chrome.send(ComparisonGuests.message, args);
    }

    /** Keeps `engine` as the binding that reports `pageId`, as the host makes its guest. */
    public adopt(pageId: string, engine: RegisteredEngine): void {
        this.pages.set(pageId, engine);
    }

    /** Keeps `engine` as the binding that reports the erasure `erasureId` once the host finishes it. */
    public awaitErasure(erasureId: string, engine: RegisteredEngine): void {
        this.erasures.set(erasureId, engine);
    }

    /** Takes Escape from the guest of `page` while it shows, until the returned function gives it back. */
    public holdEscape(page: string, close: () => void): () => void {
        this.escape.set(page, close);
        this.send("holdEscape", page);
        return (): void => {
            this.escape.delete(page);
            this.send("releaseEscape", page);
        };
    }

    // #endregion

    // #region Actions - Events

    /** What the host told of a guest, as the event it names; a name the interface does not know means nothing. */
    private heard(name: string, heard: HeardGuestEvent): void {
        ComparisonGuestEvent.named(name)?.happen(this, heard);
    }

    /** The binding that reports `pageId`, while the host has its guest. */
    public engineOf(pageId: string): RegisteredEngine | undefined {
        return this.pages.get(pageId);
    }

    /** Reports the erasure `erasureId` finished, as the host says it did. */
    public erased(erasureId: string, erased: boolean): void {
        const engine = this.erasures.get(erasureId);
        this.erasures.delete(erasureId);
        void engine?.report(DataErased({ erasureId, erased }));
    }

    /** Closes the page the person pressed Escape on, where something holds Escape for it. */
    public pressEscape(pageId: string): void {
        this.escape.get(pageId)?.();
    }

    /** Forgets `pageId`'s guest and reports it closed, once. */
    public closed(pageId: string, engine: RegisteredEngine): void {
        if (!this.pages.delete(pageId)) return;
        this.surfaces.delete(pageId);
        this.committed.delete(pageId);
        this.painted.delete(pageId);
        this.escape.delete(pageId);
        void engine.report(PageClosed({ pageId, restoreState: null }));
    }

    // #endregion
}
