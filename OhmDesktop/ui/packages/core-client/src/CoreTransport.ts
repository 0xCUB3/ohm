/**
 * How the interface reaches the native core. The core's C ABI is synchronous;
 * from a page every call is a message to the browser process, so each answers
 * asynchronously with the status and bytes the C call returned. The bytes are
 * the contract wire format, which only the interface reads.
 */
export interface CoreReply {
    readonly status: number;
    readonly bytes: Uint8Array;
}

/** The asynchronous bridge from the desktop interface to a native core host. */
export interface CoreTransport {
    create(fingerprint: Uint8Array, configuration: Uint8Array): Promise<CoreReply>;
    dispatch(intent: Uint8Array, signal?: AbortSignal): Promise<CoreReply>;
    query(query: Uint8Array, signal?: AbortSignal): Promise<CoreReply>;
    drain(): Promise<CoreReply>;
    endTurn(): Promise<CoreReply>;
    registerEngine(fingerprint: Uint8Array, registration: Uint8Array): Promise<CoreReply>;
    report(engine: bigint, event: Uint8Array): Promise<CoreReply>;
    ask(engine: bigint, question: Uint8Array): Promise<CoreReply>;
    /** A page request to the page's engine binding directly, where the host carries one. */
    request?(request: Uint8Array, signal?: AbortSignal): Promise<CoreReply>;
    /** The batch a wake drained: what the core changed on its own. */
    onChanges?: (reply: CoreReply) => void;
    /** A command the core issued to an engine the interface registered. */
    onCommand?: (engine: bigint, command: Uint8Array) => void;
}

/** `ohm_status_t` values the interface acts on (`ohm_core.h`, `ohm_app.h`). */
export const CoreStatus = Object.freeze({ ok: 0, empty: 1, rejected: 6 });
