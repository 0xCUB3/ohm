import type { SiteOrigin } from "@ohm/contracts";
import type { CopiedLink } from "@ohm/contracts";

import type { ShellNoticeKind } from "./ShellEngineNoticeKind";
import type { ShellMenuSource } from "./ShellMenuSource";
import type { ShellPageMediaType } from "./ShellPageMediaType";
import type { ShellPageMenuRole } from "./ShellPageMenuRole";
import type { ShellPageMenuRowKind } from "./ShellPageMenuRowKind";
import type { ShellWindowKind } from "./ShellWindowKind";

/**
 * This installed build and where its updates come from, as packaging wrote
 * them beside the engine (`update.json`): its version and build number, the
 * channel it was packaged for, and the folder its feeds are in.
 */
export interface ShellUpdateSettings {
    readonly version: string;
    readonly build: number;
    readonly channel: string;
    readonly feedBase: string;
}

/**
 * A precision touchpad's scroll over the interface with the phases the system
 * gave it, which the page's wheel events leave out: blink's
 * WebMouseWheelEvent phase flags, the DOM wheel event's deltas, the place in
 * the interface, all in CSS pixels, and when, in seconds on the engine's clock.
 */
export interface ShellWheel {
    readonly phase: number;
    readonly momentumPhase: number;
    readonly deltaX: number;
    readonly deltaY: number;
    readonly x: number;
    readonly y: number;
    readonly time: number;
}

/** Progress or completion of a history swipe on an embedded page. */
export interface ShellHistorySwipe {
    readonly pageId: string;
    /** Negative progress goes Back, positive goes Forward, and zero clears the indicator. */
    readonly progress: number;
    readonly complete: boolean;
}

/** The window around the interface, which the interface draws the buttons of. */
export interface ShellFrame {
    /** Whether the system is drawing a native backdrop behind the interface. */
    readonly hasWindowMaterial?: boolean;
    readonly maximized: boolean;
    readonly fullscreen: boolean;
    /** The embedded page filling the window, if a page requested full screen. */
    readonly fullscreenPageId?: string;
    /** The requesting origin while the fullscreen disclosure is visible. */
    readonly fullscreenOrigin?: string;
    /** Whether this is the window in use. */
    readonly active: boolean;
}

/** The Space and profile a blank window borrows. */
export interface ShellBlankWindow {
    readonly spaceId: string;
    readonly profileId: string;
}

/** Content the calling window hands to the system share sheet. */
export interface ShellShare {
    readonly title: string;
    readonly text?: string;
    readonly address?: CopiedLink;
    readonly files?: readonly string[];
}

/** The pending opens held while the launch chooses whether to show a browser window. */
export interface ShellDeferredLaunch {
    readonly urls: readonly string[];
    readonly stack: readonly string[];
    readonly opensQuickWindow: boolean;
}

/** Who the shell says this interface is. */
export interface ShellHello {
    readonly window: string;
    readonly userData: string;
    readonly frame?: ShellFrame;
    /** Whether this is the window a launch opens before the core names the saved window it is. */
    readonly launch?: boolean;
    readonly defersBrowser?: boolean;
    /** Whether a precision touchpad's phases arrive (`onWheel`), as an engine that predates them never says. */
    readonly wheelPhases?: boolean;
    readonly passwordManagement?: boolean;
    /** What the window shows; an engine that predates kinds opens only browser windows. */
    readonly kind: ShellWindowKind;
    /** What a Quick Window shows, as the window that opened it described it (`openQuickWindow`), or null. */
    readonly quick: string | null;
    readonly blank: ShellBlankWindow | null;
}

/**
 * A key the window binds to one of its commands, and who answers it while a
 * focused page or field uses it too, as the core's shortcut preference says.
 */
export interface ShellShortcut {
    /** The command's name, which `onShortcut` hears. */
    readonly command: string;
    /** The key's Windows virtual-key code, as Chromium's accelerators match keys. */
    readonly key: number;
    readonly control: boolean;
    readonly shift: boolean;
    readonly alt: boolean;
    /** The command runs before a focused page sees the key. */
    readonly beforePage: boolean;
    /** A quick second press of keys a page kept runs the command. */
    readonly secondPress: boolean;
    /** The keys edit text, so a focused page or field sees them first. */
    readonly yieldsToText: boolean;
}

/**
 * What a fetch brought: the response's status, 0 when none arrived; its text,
 * null unless a 2xx response brought UTF-8; its validators; and whether it
 * grew past the longest list the core keeps.
 */
export interface ShellFetched {
    readonly status: number;
    readonly text: string | null;
    readonly entityTag: string | null;
    readonly lastModified: string | null;
    readonly tooLarge: boolean;
}

/** Files an Open dialog offers: a choice named `description`, of the files with these extensions, without dots. */
export interface ShellFileFilter {
    readonly description: string;
    readonly extensions: readonly string[];
}

/** What the person chose in a Save As dialog the shell wrote a file for: the path written, or null with nothing saved. */
export interface ShellSavedFile {
    readonly saved: boolean;
    readonly path: string | null;
}

/**
 * What a session that could not open has to recover from, as the Mac's
 * `BrowserSessionRecovery` reads it: the folder the core keeps the session
 * in, and when its recovery checkpoint was saved, if it has one.
 */
export interface ShellSessionRecovery {
    readonly directory: string;
    readonly checkpoint: Date | null;
}

/** The keys Chromium gives a page menu row: a Windows virtual-key code and its modifiers. */
export interface ShellPageMenuKeys {
    readonly key: number;
    readonly control: boolean;
    readonly shift: boolean;
    readonly alt: boolean;
}

/** What a page's context menu was opened on, as the shell sends it (`Describe` in `ohm_page_menu.cc`). */
export interface ShellPageMenuParamsPayload {
    readonly x: number;
    readonly y: number;
    readonly source: string;
    readonly linkUrl: string;
    readonly linkText: string;
    readonly srcUrl: string;
    readonly mediaType: string;
    readonly hasImageContents: boolean;
    readonly selectionText: string;
    readonly isEditable: boolean;
    readonly canCheckSpelling: boolean;
    readonly misspelledWord: string;
    readonly pageUrl: string;
    readonly frameUrl: string;
    readonly isMainFrame: boolean;
}

/** One of Chromium's rows in a page's context menu, as the shell sends it (`RowsOf` in `ohm_page_menu.cc`). */
export interface ShellPageMenuRowPayload {
    readonly token: string;
    readonly commandId: number;
    readonly kind: string;
    readonly title?: string;
    readonly enabled?: boolean;
    readonly checked?: boolean;
    readonly keys?: ShellPageMenuKeys;
    readonly role?: string;
    readonly submenu?: readonly ShellPageMenuRowPayload[];
}

/**
 * What a page's context menu was opened on: where, in the interface's CSS
 * pixels; how the person asked; and the link, media, selection or field
 * under it. Addresses are empty when there is none.
 */
export interface ShellPageMenuParams {
    readonly x: number;
    readonly y: number;
    readonly source: ShellMenuSource;
    readonly linkUrl: string;
    readonly linkText: string;
    readonly srcUrl: string;
    readonly mediaType: ShellPageMediaType;
    readonly hasImageContents: boolean;
    readonly selectionText: string;
    readonly isEditable: boolean;
    readonly canCheckSpelling: boolean;
    readonly misspelledWord: string;
    readonly pageUrl: string;
    readonly frameUrl: string;
    readonly isMainFrame: boolean;
}

/**
 * One of Chromium's rows in a page's context menu, named by its `token` when
 * the person chooses it. `role` says which row Ohm knows it as, such as
 * Copy Link Address, which Ohm runs itself; a separator has no title.
 */
export interface ShellPageMenuRow {
    readonly token: string;
    readonly commandId: number;
    readonly kind: ShellPageMenuRowKind;
    readonly title: string;
    readonly enabled: boolean;
    readonly checked: boolean;
    readonly keys: ShellPageMenuKeys | null;
    readonly role: ShellPageMenuRole | null;
    readonly submenu: readonly ShellPageMenuRow[];
}

/** Where a link was in the embedded page, in the shell's device-independent pixels. */
export interface ShellLinkBounds {
    readonly x: number;
    readonly y: number;
    readonly width: number;
    readonly height: number;
}

/** The only credential choice data the native core sends to the interface. */
export interface ShellLoginChoice {
    readonly handle: string;
    readonly label: string;
    readonly detail: string | null;
}

/** The redacted prompt for one document. The host retains the credential and the document identity. */
/** A native vault row. Only its display labels, health findings and revision cross the shell. */
export interface ShellSavedLogin {
    readonly id: string;
    readonly owner: string;
    readonly revision: string;
    readonly website: string;
    readonly username: string;
    readonly name: string | null;
    readonly concerns: readonly string[];
    readonly additionalSites: readonly string[];
    readonly hasNotes: boolean;
    readonly hasCode: boolean;
}

export interface ShellPasswordSpace {
    readonly id: string;
    readonly name: string;
    readonly isLocked: boolean;
}

export interface ShellPasswordList {
    readonly space: string | null;
    readonly spaces: readonly ShellPasswordSpace[];
    readonly group: readonly ShellPasswordSpace[];
    readonly records: readonly ShellSavedLogin[];
    readonly unreadable: number;
    readonly ownedCount?: number;
    readonly available: boolean;
}

export interface ShellPasswordFilter {
    readonly search: string;
    readonly sort: string;
    readonly concern: string;
}

export interface ShellPasswordSelection {
    readonly space: string;
    readonly records: readonly Pick<ShellSavedLogin, "id" | "owner" | "revision">[];
    readonly destination?: string;
}

/** A candidate from a password file, identified by its row. The host retains the password and details. */
export interface ShellPasswordImportCandidate {
    readonly choice: string;
    readonly row: number;
    readonly name: string | null;
    readonly changesPassword: boolean;
}

export interface ShellPasswordImportAccount {
    readonly website: string;
    readonly username: string;
    readonly candidates: readonly ShellPasswordImportCandidate[];
    readonly hasSavedPassword: boolean;
    readonly requiresChoice: boolean;
    readonly suggestedRow: number | null;
    readonly repeatedRows: number;
}

export interface ShellPasswordImportIssue {
    readonly row: number;
    readonly message: string;
}

export interface ShellPasswordImportPreview {
    readonly id: string | null;
    readonly destination: string;
    readonly format: string;
    readonly accounts: readonly ShellPasswordImportAccount[];
    readonly validRows: number;
    readonly warnings: readonly ShellPasswordImportIssue[];
    readonly rejections: readonly ShellPasswordImportIssue[];
    readonly error: string | null;
}

export interface ShellPasswordImportResult {
    readonly imported: number;
    readonly skipped: number;
    readonly rejected: number;
    readonly error: string | null;
}

export interface ShellLoginOffer {
    readonly isAddress?: boolean;
    readonly isCard?: boolean;
    readonly footnote?: string | null;
    readonly title: string;
    readonly origin: string;
    readonly field: { readonly x: number; readonly y: number; readonly width: number; readonly height: number } | null;
    readonly choices: readonly ShellLoginChoice[];
    readonly dismissLabel: string | null;
    readonly notNow: ShellLoginChoice | null;
    readonly never: ShellLoginChoice | null;
    readonly reoffer: ShellLoginChoice | null;
}

/** What Ohm's Chromium shell calls into the interface (`ohm_desktop_ui.h`). */
export interface ShellLinkPull {
    readonly pageId: string;
    readonly url: string;
    readonly originX: number;
    readonly originY: number;
    readonly x: number;
    readonly y: number;
    readonly time: number;
    readonly began: boolean;
    readonly released: boolean;
    readonly cancelled: boolean;
}

export interface ShellSidePanel {
    readonly pageId: string;
    readonly extensionId: string;
    readonly title: string;
    readonly contentId: string;
}

export interface ShellExternalApplication {
    readonly request: string;
    readonly pageId: string;
    readonly destination: string;
    readonly origin: SiteOrigin;
}

export interface ShellCallbacks {
    ohmExternalApplication?: (request: string, pageId: string, destination: string, origin: SiteOrigin) => void;
    ohmKernelReply?: (id: number, status: number, bytes: string) => void;
    ohmKernelChanges?: (status: number, bytes: string) => void;
    ohmSidePanelsChanged?: () => void;
    ohmEnginePresentation?: (bytes: string, linkBounds: ShellLinkBounds | null) => void;
    ohmPageZoomChanged?: (pageId: string, factor: number) => void;
    ohmPageZoomStep?: (pageId: string, zoomIn: boolean) => void;
    ohmLinkPull?: (report: ShellLinkPull) => void;
    ohmHistorySwipe?: (pageId: string, progress: number, complete: boolean) => void;
    ohmLoginOffer?: (page: string, zoom: number, offer: string) => void;
    ohmLoginKey?: (action: string) => void;
    ohmReplaceEngineAutofillPage?: (page: string, empty: boolean) => void;
    ohmUnavailable?: (feature: number) => void;
    ohmWindowState?: (state: ShellFrame) => void;
    ohmShortcut?: (command: string) => void;
    ohmPageKept?: (command: string) => void;
    ohmCloseRequested?: (last: boolean, stack: readonly string[], pages: readonly string[], reason?: string) => void;
    ohmEngineNotice?: (message: string, kind: ShellNoticeKind) => void;
    ohmWheel?: (
        phase: number,
        momentumPhase: number,
        deltaX: number,
        deltaY: number,
        x: number,
        y: number,
        time: number,
    ) => void;
    ohmOpenExternal?: (urls: readonly string[], stack: readonly string[]) => void;
    ohmOpenAddresses?: (urls: readonly string[]) => void;
    ohmUpdateProgress?: (received: number, total: number) => void;
    ohmPageMenu?: (
        token: number,
        page: string,
        params: ShellPageMenuParamsPayload,
        items: readonly ShellPageMenuRowPayload[],
    ) => void;
}
