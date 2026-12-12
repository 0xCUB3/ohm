import type { CoreReply } from "./CoreTransport";

// #region Types

/** The sink that receives each decoded frame from the development bridge WebSocket. */
export interface DevSocketReceiver {
    deliverChanges(reply: CoreReply): void;
    deliverCommand(engine: bigint, command: Uint8Array): void;
    deliverReply(id: number, reply: CoreReply): void;
}

// #endregion

/**
 * An incoming binary frame kind on the development bridge WebSocket protocol
 * (`OhmDesktop/devhost/CoreSession.cs`): core-initiated change batches (`0xf0`),
 * engine commands (`0xf1`), or replies (`op | 0x80`) to outstanding requests.
 */
export class DevSocketFrame {
    // #region Static Variables

    /** A drained batch of core-initiated changes: `[0xf0][status: i32][bytes...]`. */
    public static readonly changes = new DevSocketFrame(0xf0, "changes", 5, true, false);

    /** A command the core issued to a registered engine: `[0xf1][engine: u64][bytes...]`. */
    public static readonly command = new DevSocketFrame(0xf1, "command", 9, false, true);

    /** A reply to an outstanding request: `[op | 0x80][id: u32][status: i32][bytes...]`. */
    public static readonly reply = new DevSocketFrame(null, "reply", 9, false, false);

    /** Every incoming frame kind on the development bridge. */
    public static readonly all: readonly DevSocketFrame[] = [
        DevSocketFrame.changes,
        DevSocketFrame.command,
        DevSocketFrame.reply,
    ];

    // #endregion

    // #region Variables

    /** The leading wire opcode byte for push frames, or null for request replies (`op | 0x80`). */
    public readonly tag: number | null;
    private readonly name: string;
    private readonly minimumBytes: number;
    private readonly isChanges: boolean;
    private readonly isCommand: boolean;

    // #endregion

    // #region Constructors

    private constructor(
        tag: number | null,
        name: string,
        minimumBytes: number,
        isChanges: boolean,
        isCommand: boolean,
    ) {
        this.tag = tag;
        this.name = name;
        this.minimumBytes = minimumBytes;
        this.isChanges = isChanges;
        this.isCommand = isCommand;
    }

    // #endregion

    // #region Actions - Dispatch

    /** Selects the frame kind for the leading opcode byte `tag`, defaulting to a request reply. */
    public static forTag(tag: number | undefined): DevSocketFrame {
        if (tag === DevSocketFrame.changes.tag) return DevSocketFrame.changes;
        if (tag === DevSocketFrame.command.tag) return DevSocketFrame.command;
        return DevSocketFrame.reply;
    }

    /** Decodes `frame` and delivers it to `receiver`, reporting truncated frames instead of throwing. */
    public deliver(frame: Uint8Array, receiver: DevSocketReceiver): void {
        if (frame.byteLength < this.minimumBytes) {
            globalThis.reportError(
                new Error(
                    `Truncated development bridge ${this.name} frame: needed at least ${this.minimumBytes} bytes, got ${frame.byteLength}.`,
                ),
            );
            return;
        }
        if (this.isChanges) {
            receiver.deliverChanges({ status: this.readInt32(frame, 1), bytes: frame.subarray(5) });
            return;
        }
        if (this.isCommand) {
            const view = new DataView(frame.buffer, frame.byteOffset, frame.byteLength);
            receiver.deliverCommand(view.getBigUint64(1, true), frame.subarray(9));
            return;
        }
        receiver.deliverReply(this.readUint32(frame, 1), {
            status: this.readInt32(frame, 5),
            bytes: frame.subarray(9),
        });
    }

    private readInt32(frame: Uint8Array, offset: number): number {
        return (
            (frame[offset] ?? 0) |
            ((frame[offset + 1] ?? 0) << 8) |
            ((frame[offset + 2] ?? 0) << 16) |
            ((frame[offset + 3] ?? 0) << 24)
        );
    }

    private readUint32(frame: Uint8Array, offset: number): number {
        return this.readInt32(frame, offset) >>> 0;
    }

    // #endregion
}
