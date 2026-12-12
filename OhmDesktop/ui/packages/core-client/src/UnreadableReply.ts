import { WireReader } from "@ohm/contracts";

/**
 * A reply from the core the interface could not read, which is a contract or
 * build bug and never a refusal. It names what the reply answered, the query
 * or intent kind, and is reported where it happens, before the caller sees it,
 * so no caller has to report it again and none can hide it.
 */
export class UnreadableReply extends Error {
    // #region Constructors

    /** The failure `cause` reading the core's reply to `answering`. */
    public constructor(answering: string, cause: unknown) {
        super(`The core's reply to ${answering} could not be read: ${String(cause)}`, { cause });
        this.name = "UnreadableReply";
    }

    // #endregion

    // #region Actions - Reading

    /**
     * Reads `bytes`, the whole of the core's reply to `answering`, with
     * `read`. Bytes it cannot read, or bytes left over, are reported with
     * `reportError` and rejected as an UnreadableReply.
     */
    public static read<T>(answering: string, bytes: Uint8Array, read: (reader: WireReader) => T): T {
        try {
            const reader = new WireReader(bytes);
            const value = read(reader);
            reader.ensureEnd();
            return value;
        } catch (error: unknown) {
            const unreadable = new UnreadableReply(answering, error);
            globalThis.reportError(unreadable);
            throw unreadable;
        }
    }

    // #endregion
}
