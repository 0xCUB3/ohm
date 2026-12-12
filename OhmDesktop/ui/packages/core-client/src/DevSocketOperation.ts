/**
 * An outgoing request opcode on the development bridge WebSocket protocol
 * (`OhmDesktop/devhost/CoreSession.cs`). Each member knows its wire byte and
 * frames requests with `[op: u8][id: u32]` followed by the operation's payload.
 */
export class DevSocketOperation {
    // #region Static Variables

    /** Creates the native core app instance from a contract fingerprint and configuration. */
    public static readonly create = new DevSocketOperation(1);

    /** Dispatches an encoded intent to the core. */
    public static readonly dispatch = new DevSocketOperation(2);

    /** Sends an encoded query to the core. */
    public static readonly query = new DevSocketOperation(3);

    /** Drains pending changes produced asynchronously by the core. */
    public static readonly drain = new DevSocketOperation(4);

    /** Marks the end of a host turn after draining. */
    public static readonly endTurn = new DevSocketOperation(5);

    /** Registers an engine binding with its fingerprint and registration payload. */
    public static readonly registerEngine = new DevSocketOperation(6);

    /** Reports an engine event for a registered engine handle. */
    public static readonly report = new DevSocketOperation(7);

    /** Sends an engine question for a registered engine handle. */
    public static readonly ask = new DevSocketOperation(8);

    /** Every outgoing development-bridge operation, in wire-code order. */
    public static readonly all: readonly DevSocketOperation[] = [
        DevSocketOperation.create,
        DevSocketOperation.dispatch,
        DevSocketOperation.query,
        DevSocketOperation.drain,
        DevSocketOperation.endTurn,
        DevSocketOperation.registerEngine,
        DevSocketOperation.report,
        DevSocketOperation.ask,
    ];

    private static readonly headerBytes = 5;
    private static readonly lengthPrefixBytes = 4;
    private static readonly engineHandleBytes = 8;

    // #endregion

    // #region Variables

    private readonly code: number;

    // #endregion

    // #region Constructors

    private constructor(code: number) {
        this.code = code;
    }

    // #endregion

    // #region Actions - Framing

    /** Encodes a request with no payload bytes. */
    public frameEmpty(id: number): Uint8Array<ArrayBuffer> {
        const frame = new Uint8Array(DevSocketOperation.headerBytes);
        this.writeHeader(frame, id);
        return frame;
    }

    /** Encodes a request carrying a single payload buffer. */
    public framePayload(id: number, payload: Uint8Array): Uint8Array<ArrayBuffer> {
        const frame = new Uint8Array(DevSocketOperation.headerBytes + payload.byteLength);
        this.writeHeader(frame, id);
        frame.set(payload, DevSocketOperation.headerBytes);
        return frame;
    }

    /** Encodes a request carrying a length-prefixed fingerprint followed by a payload buffer. */
    public framePrefixed(id: number, fingerprint: Uint8Array, payload: Uint8Array): Uint8Array<ArrayBuffer> {
        const prefixOffset = DevSocketOperation.headerBytes;
        const fingerprintOffset = prefixOffset + DevSocketOperation.lengthPrefixBytes;
        const payloadOffset = fingerprintOffset + fingerprint.byteLength;
        const frame = new Uint8Array(payloadOffset + payload.byteLength);
        this.writeHeader(frame, id);
        this.writeUint32(frame, prefixOffset, fingerprint.byteLength);
        frame.set(fingerprint, fingerprintOffset);
        frame.set(payload, payloadOffset);
        return frame;
    }

    /** Encodes a request carrying a 64-bit engine handle followed by a payload buffer. */
    public frameEngine(id: number, engine: bigint, payload: Uint8Array): Uint8Array<ArrayBuffer> {
        const handleOffset = DevSocketOperation.headerBytes;
        const payloadOffset = handleOffset + DevSocketOperation.engineHandleBytes;
        const frame = new Uint8Array(payloadOffset + payload.byteLength);
        this.writeHeader(frame, id);
        new DataView(frame.buffer).setBigUint64(handleOffset, engine, true);
        frame.set(payload, payloadOffset);
        return frame;
    }

    private writeHeader(frame: Uint8Array, id: number): void {
        frame[0] = this.code;
        this.writeUint32(frame, 1, id);
    }

    private writeUint32(frame: Uint8Array, offset: number, value: number): void {
        frame[offset] = value & 0xff;
        frame[offset + 1] = (value >>> 8) & 0xff;
        frame[offset + 2] = (value >>> 16) & 0xff;
        frame[offset + 3] = (value >>> 24) & 0xff;
    }

    // #endregion
}
