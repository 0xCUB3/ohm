/**
 * Writes the positional contract wire format exactly as the core's `WireWriter`
 * (`OhmKernel/src/OhmKernel.Native/Wire`) reads it: varints for tags, counts,
 * presence-free enums and lengths; little-endian fixed-width numbers; UTF-8
 * strings after their byte length; GUIDs as their 16 big-endian bytes; dates
 * as seconds from 2001-01-01 UTC.
 */
export class WireWriter {
    // #region Static Variables

    /** 2001-01-01T00:00:00Z, the reference date dates count seconds from. */
    private static readonly referenceMilliseconds = Date.UTC(2001, 0, 1);

    private static readonly utf8Encoder = new TextEncoder();
    private static readonly guidHexPattern = /^[0-9a-fA-F]{32}$/;
    private static readonly initialCapacity = 256;

    // #endregion

    // #region Variables

    private bytes = new Uint8Array(WireWriter.initialCapacity);
    private view = new DataView(this.bytes.buffer);
    private length = 0;

    // #endregion

    // #region Actions - Writing

    /** Copies the written prefix into a tightly sized `Uint8Array`. */
    public toBytes(): Uint8Array {
        return this.bytes.slice(0, this.length);
    }

    /** Writes a union case tag as a varint. */
    public writeTag(tag: number): void {
        this.writeVarint(tag);
    }

    /** Writes a length or element count as a varint. */
    public writeCount(count: number): void {
        this.writeVarint(count);
    }

    /** Writes the presence flag preceding an optional field. */
    public writePresence(isPresent: boolean): void {
        this.writeBool(isPresent);
    }

    /** Writes an enum index as a varint. */
    public writeEnum(value: number): void {
        this.writeVarint(value);
    }

    /** Writes a non-negative safe integer in base-128 LEB128 varint encoding. */
    public writeVarint(value: number): void {
        if (!Number.isSafeInteger(value) || value < 0) throw new RangeError(`Cannot write ${value} as a varint.`);
        this.reserve(10);
        do {
            const next = value % 128;
            value = Math.floor(value / 128);
            this.bytes[this.length++] = value === 0 ? next : next | 0x80;
        } while (value !== 0);
    }

    /** Writes a single boolean byte (0 or 1). */
    public writeBool(value: boolean): void {
        this.reserve(1);
        this.bytes[this.length++] = value ? 1 : 0;
    }

    // Each write takes its offset before it reads the buffer: taking the offset
    // may grow the buffer, and the write must land in the grown one.

    /** Writes a little-endian signed 32-bit integer. */
    public writeInt32(value: number): void {
        const start = this.advance(4);
        this.view.setInt32(start, value, true);
    }

    /** Writes a little-endian signed 64-bit integer. */
    public writeInt64(value: bigint): void {
        const start = this.advance(8);
        this.view.setBigInt64(start, value, true);
    }

    /** Writes a little-endian unsigned 64-bit integer. */
    public writeUInt64(value: bigint): void {
        const start = this.advance(8);
        this.view.setBigUint64(start, value, true);
    }

    /** Writes a little-endian IEEE 754 double-precision float. */
    public writeDouble(value: number): void {
        const start = this.advance(8);
        this.view.setFloat64(start, value, true);
    }

    /** Writes a UTF-8 string preceded by its byte length. */
    public writeString(value: string): void {
        const encoded = WireWriter.utf8Encoder.encode(value);
        this.writeCount(encoded.byteLength);
        const start = this.advance(encoded.byteLength);
        this.bytes.set(encoded, start);
    }

    /** Writes raw bytes preceded by their byte length. */
    public writeBytes(value: Uint8Array): void {
        this.writeCount(value.byteLength);
        const start = this.advance(value.byteLength);
        this.bytes.set(value, start);
    }

    /** Writes a GUID string as its 16 big-endian bytes. */
    public writeGuid(value: string): void {
        const hex = value.replaceAll("-", "");
        if (!WireWriter.guidHexPattern.test(hex)) throw new RangeError(`${value} is not a GUID.`);
        const start = this.advance(16);
        for (let index = 0; index < 16; index++)
            this.bytes[start + index] = parseInt(hex.slice(index * 2, index * 2 + 2), 16);
    }

    /** Writes a `Date` as seconds from 2001-01-01 UTC. */
    public writeDate(value: Date): void {
        this.writeDouble((value.getTime() - WireWriter.referenceMilliseconds) / 1000);
    }

    /** Writes a duration in seconds. */
    public writeDuration(seconds: number): void {
        this.writeDouble(seconds);
    }

    private advance(count: number): number {
        this.reserve(count);
        const start = this.length;
        this.length += count;
        return start;
    }

    private reserve(count: number): void {
        if (this.length + count <= this.bytes.byteLength) return;
        let capacity = this.bytes.byteLength * 2;
        while (capacity < this.length + count) capacity *= 2;
        const grown = new Uint8Array(capacity);
        grown.set(this.bytes.subarray(0, this.length));
        this.bytes = grown;
        this.view = new DataView(grown.buffer);
    }

    // #endregion
}
