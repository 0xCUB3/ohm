// #region Types

/** The one action a notice may offer, as the Mac's BrowserNoticeAction. */
export interface NoticeAction {
    readonly title: string;
    readonly perform: () => void;
}

/**
 * A transient message over the window's page, as the Mac's BrowserNotice is:
 * it asks nothing of the person, and reports a copy, a refusal or how to run
 * a command. It may offer one action that undoes what it reports. A notice
 * with a `key` can be put away early by that key once what it reports no
 * longer holds.
 */
export interface WindowNotice {
    readonly message: string;
    readonly symbol: string;
    readonly key?: string;
    readonly action?: NoticeAction;
    /** What assistive technology reads where the message alone says too little, such as "Page zoom 125%". */
    readonly accessibilityLabel?: string;
    readonly announcesFailure?: boolean;
}

/** A layer that shows and dismisses posted notices. */
export interface WindowNoticeSink {
    /** Shows a replacement notice. */
    show(notice: WindowNotice): void;

    /** Puts away the notice with this key. */
    dismiss(key: string): void;
}

// #endregion

/** The notices posted by this window's interface. */
export class WindowNotices {
    // #region Static Variables

    /** The notice source shared by this window's actions and its notice layer. */
    public static readonly shared = new WindowNotices();

    // #endregion

    // #region Variables

    /** The notice layers listening in this document. */
    private readonly listeners = new Set<WindowNoticeSink>();

    // #endregion

    // #region Constructors

    /** Creates the document's notice source. */
    private constructor() {}

    // #endregion

    // #region Actions - Notices

    /** Shows `notice`, replacing any notice still showing. */
    public post(notice: WindowNotice): void {
        for (const listener of this.listeners) listener.show(notice);
    }

    /** Puts away the notice posted with `key`, if it is the one showing. */
    public dismiss(key: string): void {
        for (const listener of this.listeners) listener.dismiss(key);
    }

    /** Tells the window's notice layer when an action posts or dismisses a notice. */
    public subscribe(listener: WindowNoticeSink): () => void {
        this.listeners.add(listener);
        return () => {
            this.listeners.delete(listener);
        };
    }

    /** An action that could not run, with `reason` saying why. */
    public postFailure(reason: string): void {
        this.post({ message: reason, symbol: "exclamationmark.triangle.fill", announcesFailure: true });
    }

    // #endregion
}
