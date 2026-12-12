import type { CoreReply, CoreTransport, DevSocketTransport } from "@ohm/core-client";

import type { AnswerDelay } from "./AnswerDelay";
import type { DevPageRequests } from "./DevPageRequests";

/**
 * The development bridge as the core runs over it with the development
 * engine: intents, queries and engine traffic go over the socket to the core,
 * and what the interface asks a page directly goes to the engine's pages, as
 * the shell's bridge hands it to Chromium's binding. What the core sends back
 * arrives after the development delay the address asks for, if any.
 */
export class DevTransport implements CoreTransport {
    // #region Variables

    private readonly bridge: DevSocketTransport;
    private readonly pages: DevPageRequests;
    private readonly delay: AnswerDelay;
    private changesListener: ((reply: CoreReply) => void) | undefined;
    private commandListener: ((engine: bigint, command: Uint8Array) => void) | undefined;

    /** The batch a wake drained, which the socket delivers. */
    public get onChanges(): ((reply: CoreReply) => void) | undefined {
        return this.changesListener;
    }

    public set onChanges(listener: ((reply: CoreReply) => void) | undefined) {
        this.changesListener = listener;
        this.bridge.onChanges = listener && ((reply) => this.delay.deliver(() => listener(reply)));
    }

    /** A command the core issued an engine the interface registered, which the socket delivers. */
    public get onCommand(): ((engine: bigint, command: Uint8Array) => void) | undefined {
        return this.commandListener;
    }

    public set onCommand(listener: ((engine: bigint, command: Uint8Array) => void) | undefined) {
        this.commandListener = listener;
        this.bridge.onCommand = listener && ((engine, command) => this.delay.deliver(() => listener(engine, command)));
    }

    // #endregion

    // #region Constructors

    public constructor(bridge: DevSocketTransport, pages: DevPageRequests, delay: AnswerDelay) {
        this.bridge = bridge;
        this.pages = pages;
        this.delay = delay;
    }

    // #endregion

    // #region Actions - Core

    public create(fingerprint: Uint8Array, configuration: Uint8Array): Promise<CoreReply> {
        return this.delay.after(this.bridge.create(fingerprint, configuration));
    }

    public dispatch(intent: Uint8Array): Promise<CoreReply> {
        return this.delay.intent(this.bridge.dispatch(intent));
    }

    public query(query: Uint8Array): Promise<CoreReply> {
        return this.delay.answer(this.bridge.query(query));
    }

    public drain(): Promise<CoreReply> {
        return this.delay.after(this.bridge.drain());
    }

    public endTurn(): Promise<CoreReply> {
        return this.delay.after(this.bridge.endTurn());
    }

    // #endregion

    // #region Actions - Engines

    public registerEngine(fingerprint: Uint8Array, registration: Uint8Array): Promise<CoreReply> {
        return this.delay.after(this.bridge.registerEngine(fingerprint, registration));
    }

    public report(engine: bigint, event: Uint8Array): Promise<CoreReply> {
        return this.delay.after(this.bridge.report(engine, event));
    }

    public ask(engine: bigint, question: Uint8Array): Promise<CoreReply> {
        return this.delay.after(this.bridge.ask(engine, question));
    }

    // #endregion

    // #region Actions - Pages

    /** A request to a page, which the development engine answers at once. */
    public request(request: Uint8Array): Promise<CoreReply> {
        return Promise.resolve(this.pages.answer(request));
    }

    // #endregion
}
