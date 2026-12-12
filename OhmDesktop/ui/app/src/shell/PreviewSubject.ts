import type { DeviceAppearance, FolderState, TabState } from "@ohm/contracts";

import { FolderPreviewSubject } from "./FolderPreviewSubject";
import { TabPreviewSubject } from "./TabPreviewSubject";

// #region Types

/** The sidebar lookup a subject uses to find its target. */
export interface PreviewSubjectSource {
    readonly tabs: ReadonlyMap<string, TabState>;
    readonly space: { readonly folders: readonly FolderState[] };
}

/** The permission and lookup each preview subject owns. */
export interface PreviewSubjectReading {
    allowed(appearance: DeviceAppearance | undefined): boolean;
    tab(id: string, source: PreviewSubjectSource): TabState | undefined;
    folder(id: string, source: PreviewSubjectSource): FolderState | undefined;
}

// #endregion

/** The target a sidebar row can show alongside itself, as the Mac's BrowserTabPreviewSubject. */
export class PreviewSubject implements PreviewSubjectReading {
    // #region Static Variables

    /** A tab with the latest picture of its page. */
    public static readonly tab = new PreviewSubject("tab", new TabPreviewSubject());

    /** A folder with a searchable list of tabs. */
    public static readonly folder = new PreviewSubject("folder", new FolderPreviewSubject());

    /** The subjects the sidebar can hand to a preview. */
    public static readonly all = [PreviewSubject.tab, PreviewSubject.folder];

    // #endregion

    // #region Variables

    private readonly name: string;
    private readonly reading: PreviewSubjectReading;

    // #endregion

    // #region Constructors

    private constructor(name: string, reading: PreviewSubjectReading) {
        this.name = name;
        this.reading = reading;
    }

    // #endregion

    // #region Actions - Subjects

    /** Resolves a row's subject where the sidebar still passes its stored spelling. */
    public static named(name: string | undefined): PreviewSubject {
        return PreviewSubject.all.find((subject) => subject.name === name) ?? PreviewSubject.tab;
    }

    /** Whether the person's preferences allow this card to appear. */
    public allowed(appearance: DeviceAppearance | undefined): boolean {
        return this.reading.allowed(appearance);
    }

    /** The tab the subject shows from this lookup. */
    public tab(id: string, source: PreviewSubjectSource): TabState | undefined {
        return this.reading.tab(id, source);
    }

    /** The folder the subject shows from this list. */
    public folder(id: string, source: PreviewSubjectSource): FolderState | undefined {
        return this.reading.folder(id, source);
    }

    // #endregion
}
