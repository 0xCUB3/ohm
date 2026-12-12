import { WireFormatError } from "./WireFormatError";

/**
 * Reads the positional contract wire format exactly as the core's `WireReader`
 * (`OhmKernel/src/OhmKernel.Native/Wire`) writes it: varints for tags, counts,
 * presence-free enums and lengths; little-endian fixed-width numbers; UTF-8
 * strings after their byte length; GUIDs as their 16 big-endian bytes; dates
 * as seconds from 2001-01-01 UTC.
 */
export class WireReader {
    // #region Static Variables

    /** 2001-01-01T00:00:00Z, the reference date dates count seconds from. */
    private static readonly referenceMilliseconds = Date.UTC(2001, 0, 1);

    /** Maximum magnitude in milliseconds an ECMAScript `Date` can represent (`±8.64e15`). */
    private static readonly maxDateMilliseconds = 8.64e15;

    /** A leading U+FEFF is part of the string the core wrote, not a byte order mark. */
    private static readonly utf8Decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });

    /** Maximum 31-bit signed integer accepted for tags, counts and flags. */
    private static readonly maxInt31 = 0x7fffffff;

    /** Precomputed lowercase two-digit hex string for each byte value `0x00..0xff`. */
    private static readonly hexBytes: readonly string[] = Array.from({ length: 256 }, (_, byte) =>
        byte.toString(16).padStart(2, "0"),
    );

    // #endregion

    // #region Variables

    private readonly bytes: Uint8Array;
    private readonly view: DataView;
    private offset = 0;

    /** The number of unread bytes left in the message. */
    public get remaining(): number {
        return this.bytes.byteLength - this.offset;
    }

    // #endregion

    // #region Constructors

    /** Creates a reader positioned at the start of `bytes`. */
    public constructor(bytes: Uint8Array) {
        this.bytes = bytes;
        this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    }

    // #endregion

    // #region Actions - Reading

    /** Asserts that every byte of the message was consumed. */
    public ensureEnd(): void {
        if (this.remaining !== 0) throw new WireFormatError(`${this.remaining} unexpected trailing bytes.`);
    }

    /** Reads a union case tag as a bounded varint. */
    public readTag(): number {
        return this.readBounded(WireReader.maxInt31, "tag");
    }

    /** Reads a length or element count bounded against the remaining message size. */
    public readCount(): number {
        const count = this.readBounded(WireReader.maxInt31, "count");
        if (count > this.remaining * 8 + 1024) throw new WireFormatError(`A count of ${count} exceeds the message.`);
        return count;
    }

    /** Reads the presence flag preceding an optional field. */
    public readPresence(): boolean {
        return this.readFlag("presence");
    }

    /** Reads an enum index in `[0, count)`. */
    public readEnum(count: number): number {
        return this.readBounded(count - 1, "enum");
    }

    /** Reads a bitmask of flags and rejects bits outside `mask`. */
    public readFlags(mask: number): number {
        const value = this.readBounded(WireReader.maxInt31, "flags");
        if ((value & ~mask) !== 0) throw new WireFormatError(`Unknown flags ${value}.`);
        return value;
    }

    /** Reads a count-prefixed list by calling `element` for each item in order. */
    public readList<T>(element: () => T): T[] {
        const count = this.readCount();
        const items = new Array<T>(count);
        for (let index = 0; index < count; index++) items[index] = element();
        return items;
    }

    /** Reads a single boolean byte (0 or 1). */
    public readBool(): boolean {
        return this.readFlag("bool");
    }

    /** Reads a little-endian signed 32-bit integer. */
    public readInt32(): number {
        return this.view.getInt32(this.take(4), true);
    }

    /** Reads a little-endian signed 64-bit integer. */
    public readInt64(): bigint {
        return this.view.getBigInt64(this.take(8), true);
    }

    /** Reads a little-endian unsigned 64-bit integer. */
    public readUInt64(): bigint {
        return this.view.getBigUint64(this.take(8), true);
    }

    /** Reads a little-endian IEEE 754 double-precision float. */
    public readDouble(): number {
        return this.view.getFloat64(this.take(8), true);
    }

    /** Reads a length-prefixed UTF-8 string. */
    public readString(): string {
        const length = this.readCount();
        const start = this.take(length);
        return WireReader.utf8Decoder.decode(this.bytes.subarray(start, start + length));
    }

    /** Reads a length-prefixed byte slice into a new `Uint8Array`. */
    public readBytes(): Uint8Array {
        const length = this.readCount();
        const start = this.take(length);
        return this.bytes.slice(start, start + length);
    }

    /** Reads 16 big-endian bytes as a lowercase hyphenated GUID string. */
    public readGuid(): string {
        const start = this.take(16);
        const bytes = this.bytes;
        const hex = WireReader.hexBytes;
        return (
            `${hex[bytes[start] ?? 0]}${hex[bytes[start + 1] ?? 0]}${hex[bytes[start + 2] ?? 0]}${hex[bytes[start + 3] ?? 0]}-` +
            `${hex[bytes[start + 4] ?? 0]}${hex[bytes[start + 5] ?? 0]}-` +
            `${hex[bytes[start + 6] ?? 0]}${hex[bytes[start + 7] ?? 0]}-` +
            `${hex[bytes[start + 8] ?? 0]}${hex[bytes[start + 9] ?? 0]}-` +
            `${hex[bytes[start + 10] ?? 0]}${hex[bytes[start + 11] ?? 0]}${hex[bytes[start + 12] ?? 0]}${hex[bytes[start + 13] ?? 0]}${hex[bytes[start + 14] ?? 0]}${hex[bytes[start + 15] ?? 0]}`
        );
    }

    /** Reads a finite double offset in seconds from 2001-01-01 UTC as a valid `Date`. */
    public readDate(): Date {
        const seconds = this.readDouble();
        const milliseconds = WireReader.referenceMilliseconds + seconds * 1000;
        if (!Number.isFinite(milliseconds) || Math.abs(milliseconds) > WireReader.maxDateMilliseconds) {
            throw new WireFormatError(`A date of ${seconds} seconds is out of range.`);
        }
        return new Date(milliseconds);
    }

    /** Reads a finite duration in seconds. */
    public readDuration(): number {
        const seconds = this.readDouble();
        if (!Number.isFinite(seconds)) throw new WireFormatError(`A duration of ${seconds} seconds is out of range.`);
        return seconds;
    }

    private take(count: number): number {
        const available = this.bytes.byteLength - this.offset;
        if (count > available) throw new WireFormatError(`Needed ${count} bytes, ${available} remain.`);
        const start = this.offset;
        this.offset = start + count;
        return start;
    }

    private readFlag(what: string): boolean {
        const byte = this.bytes[this.take(1)];
        if (byte === 0) return false;
        if (byte === 1) return true;
        throw new WireFormatError(`A ${what} byte of ${byte}.`);
    }

    /** A varint no larger than `maximum`, which must fit a 31-bit integer. */
    private readBounded(maximum: number, what: string): number {
        const bytes = this.bytes;
        const end = bytes.byteLength;
        let offset = this.offset;
        let value = 0;
        let shift = 0;
        for (;;) {
            if (offset >= end) {
                this.offset = offset;
                throw new WireFormatError("Needed 1 bytes, 0 remain.");
            }
            const byte = bytes[offset++];
            if (byte === undefined) {
                this.offset = offset;
                throw new WireFormatError(`Unexpected end of message while reading ${what}.`);
            }
            value += (byte & 0x7f) * 2 ** shift;
            if ((byte & 0x80) === 0) break;
            shift += 7;
            if (shift > 35) {
                this.offset = offset;
                throw new WireFormatError(`An overlong ${what}.`);
            }
        }
        this.offset = offset;
        if (value > maximum) throw new WireFormatError(`A ${what} of ${value} exceeds ${maximum}.`);
        return value;
    }

    // #endregion
}
