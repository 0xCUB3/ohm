import { SidebarChromeLabel } from "@ohm/contracts";

import { BrandColorStyle } from "../../appearance/BrandColorStyle";
import { SpecialKey } from "../../core/SpecialKey";
import type { Session } from "../../Session";
import { TabStatus } from "./TabStatus";
import type { TabStatusMark } from "./TabStatusMark";
import { TabStatusSource } from "./TabStatusSource";

// #region Types

/** The tab whose statuses a row or tile shows, read as it stands now. */
export interface TabStatusInput {
    readonly session: Session;
    readonly pageId: string | null;
}

// #endregion

/**
 * The statuses one row or pinned tile shows for its tab, as the Mac's
 * `BrowserTabStatusBadgeHost` and `BrowserTabStatusSurfaces` draw them: the
 * badge for the first status the page is in, beside the favicon or in its
 * place as the person chose; bars across the tab while it plays sound, where
 * the person keeps them; and an outline while another page shares it.
 */
export class TabStatusPresentation {
    // #region Variables

    private readonly input: TabStatusInput;

    /** The tab's page as its marks read it, or null for a tab without one. */
    private readonly source = $derived.by(() => {
        const { session, pageId } = this.input;
        return pageId ? new TabStatusSource(session.core, pageId) : null;
    });

    /** The marks the tab wears now, in the order statuses list them. */
    private readonly marks = $derived.by<readonly TabStatusMark[]>(() =>
        this.source ? TabStatus.marks(this.source) : [],
    );

    /** The mark the badge shows: the first status the page is in. */
    public readonly mark = $derived.by<TabStatusMark | null>(() => this.marks[0] ?? null);

    /** Whether the badge shows in place of the tab's favicon. */
    public get replacesIcon(): boolean {
        return !!this.mark && this.input.session.appearance.current.tabs.statusStyle.replacesIcon;
    }

    /** Whether bars that follow the page's sound fill the tab. */
    public get drawsEqualizer(): boolean {
        return (
            this.marks.some((mark) => mark.drawsEqualizer) &&
            this.input.session.appearance.current.tabs.showsAudioVisualizer
        );
    }

    /** The tint the tab's outline takes while a status outlines it, or null. */
    public get outline(): string | null {
        return this.marks.find((mark) => mark.outlines)?.tint ?? null;
    }

    /** The colour the bars take: the one the page declares, or the window's accent. */
    public get barColor(): string {
        const theme = this.source?.siteTheme;
        return theme ? BrandColorStyle.css(theme) : "var(--chrome-accent)";
    }

    // #endregion

    // #region Constructors

    /** Follows `input`'s tab for the lifetime of its row or tile. */
    public constructor(input: TabStatusInput) {
        this.input = input;
    }

    // #endregion

    // #region Actions - Accessibility

    /** The tab's spoken state, including any marks that share its badge. */
    public description(loaded: boolean, pinned: boolean): string {
        return TabStatusPresentation.describe(this.marks, loaded, pinned);
    }

    /** The state of a pinned tile whose name belongs to the grid item. */
    public static pinnedDescription(session: Session, pageId: string | null, loaded: boolean): string {
        const marks = pageId ? TabStatus.marks(new TabStatusSource(session.core, pageId)) : [];
        return TabStatusPresentation.describe(marks, loaded, true);
    }

    private static describe(marks: readonly TabStatusMark[], loaded: boolean, pinned: boolean): string {
        const residency = loaded ? SidebarChromeLabel.loaded.text : SidebarChromeLabel.notLoaded.text;
        const state = [residency, ...marks.map((mark) => mark.title)];
        if (pinned) state.unshift(SidebarChromeLabel.pinned.text);
        return state.join(", ");
    }

    // #endregion

    // #region Actions - Pressing

    /** Runs the badge's action, and keeps the press from the row or tile beneath it. */
    public press(event: Event): void {
        event.stopPropagation();
        event.preventDefault();
        if (this.mark && this.source) this.mark.action.run(this.source);
    }

    /** Activates the badge with the same keys as the containing row. */
    public keyDown(event: KeyboardEvent): void {
        if (!SpecialKey.returnKey.matches(event) && !SpecialKey.space.matches(event)) return;
        if (event.repeat) {
            this.hold(event);
            event.preventDefault();
            return;
        }
        this.press(event);
    }

    /** Keeps a press on the badge from starting the row's or tile's own press. */
    public hold(event: Event): void {
        event.stopPropagation();
    }

    /** Hears the engine's measure of the page's sound until the answer is called. */
    public listen(listener: (bands: Uint8Array) => void): () => void {
        return this.source?.listen(listener) ?? (() => undefined);
    }

    // #endregion
}
