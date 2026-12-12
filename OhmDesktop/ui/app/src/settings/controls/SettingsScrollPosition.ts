import { type Attachment, createAttachmentKey } from "svelte/attachments";

// #region Types

type ScrollEvent = Event & { currentTarget: HTMLDivElement };

interface ScrollBinding {
    readonly [key: symbol]: Attachment<HTMLDivElement>;
    readonly onscroll: (event: ScrollEvent) => void;
}

// #endregion

/** One Settings page's scroll position in the map shared by its window. */
export class SettingsScrollPosition {
    // #region Variables

    private readonly positions: Map<string, number>;
    private readonly key: string;

    // #endregion

    // #region Constructors

    /** Remembers the position of the page identified by the window's key. */
    public constructor(positions: Map<string, number>, key: string) {
        this.positions = positions;
        this.key = key;
    }

    // #endregion

    // #region Actions - Scrolling

    /** Supplies the attachment and scroll handler used by the existing page bindings. */
    public static binding(positions: Map<string, number>, key: string): ScrollBinding {
        const position = new SettingsScrollPosition(positions, key);
        return {
            [createAttachmentKey()]: position.restore.bind(position),
            onscroll: position.save.bind(position),
        };
    }

    private restore(element: HTMLDivElement): void {
        element.scrollTop = this.positions.get(this.key) ?? 0;
    }

    private save(event: ScrollEvent): void {
        this.positions.set(this.key, event.currentTarget.scrollTop);
    }

    // #endregion
}
