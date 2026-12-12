/** A member card slot within a Split View column row. */
export interface ColumnMemberSlot {
    readonly key: string;
    readonly tabId: string;
    readonly index: number;
    readonly fraction: number;
}

/** A drop-placeholder slot rendered while a sidebar lift aims at the row. */
export interface ColumnPlaceholderSlot {
    readonly key: string;
    readonly index: number;
    readonly fraction: number;
}

/** A gap slot between adjacent cards or placeholders, optionally holding an interactive divider. */
export interface ColumnGapSlot {
    readonly key: string;
    readonly divider: number | null;
}

/** One positioned child in the column row: a member card, a drop placeholder, or a divider gap. */
export class ColumnEntry {
    // #region Variables

    /** The stable DOM key for this child in the row. */
    public readonly key: string;

    /** The member slot details when this entry represents a tab card. */
    public readonly member: ColumnMemberSlot | null;

    /** The placeholder details when this entry represents a drop target column. */
    public readonly placeholder: ColumnPlaceholderSlot | null;

    /** The gap details when this entry separates two columns. */
    public readonly gap: ColumnGapSlot | null;

    // #endregion

    // #region Constructors

    private constructor(
        key: string,
        member: ColumnMemberSlot | null,
        placeholder: ColumnPlaceholderSlot | null,
        gap: ColumnGapSlot | null,
    ) {
        this.key = key;
        this.member = member;
        this.placeholder = placeholder;
        this.gap = gap;
    }

    // #endregion

    // #region Actions - Construction

    /** Creates a member card entry. */
    public static forMember(slot: ColumnMemberSlot): ColumnEntry {
        return new ColumnEntry(slot.key, slot, null, null);
    }

    /** Creates a drop placeholder entry. */
    public static forPlaceholder(slot: ColumnPlaceholderSlot): ColumnEntry {
        return new ColumnEntry(slot.key, null, slot, null);
    }

    /** Creates a divider gap entry. */
    public static forGap(slot: ColumnGapSlot): ColumnEntry {
        return new ColumnEntry(slot.key, null, null, slot);
    }

    // #endregion

    // #region Actions - Layout

    /** The key and drawn size that can change the row's motion. */
    public layoutToken(widths: readonly number[]): string {
        const slot = this.member ?? this.placeholder;
        return `${this.key} ${slot ? (widths[slot.index] ?? slot.fraction) : ""}`;
    }

    // #endregion
}
