import {
    type BrandColor,
    type GuideChapter,
    GuideLabel,
    PracticeAction,
    type PracticeDocument,
    ShortcutCommand,
    type SpaceState,
    type TabState,
    TextFormat,
    type WindowState,
} from "@ohm/contracts";
import { brand } from "@ohm/design";

import { Browsing } from "../core/Browsing";
import { ShortcutKeys } from "../core/ShortcutKeys";
import type { Session } from "../Session";
import { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
import { HeldModifiers } from "../shell/HeldModifiers.svelte";
import { WindowQuestions } from "../shell/questions/WindowQuestions.svelte";
import { SidebarCommandContext } from "../shell/Sidebar/SidebarCommandContext";
import { SidebarMenus } from "../shell/Sidebar/SidebarMenus";
import { WindowSidebar } from "../shell/Sidebar/WindowSidebar.svelte";
import type { SpaceCards } from "../shell/SpaceCards";
import { WindowContents } from "../shell/WindowContents.svelte";
import { WindowClipboard } from "../WindowClipboard";
import { PracticeActionPerformer } from "./PracticeActionPerformer";
import type { PracticeSession } from "./PracticeSession.svelte";

/**
 * Getting Started's practice window as a window of its own, as the Mac's
 * BrowserGettingStartedPracticeWindow is: its sidebar, the sidebar's menus,
 * which ask the core under the practice's own window on the browser window's
 * menu layer, what performs what the core asks of the practice window, and the
 * derived view state and labels `PracticeWindow.svelte` binds to.
 */
export class PracticeWindowModel {
    // #region Static Variables

    /** The practice window's focus, which it never has: the browser window that holds it does. */
    private static readonly focus = { isFocused: false } as const;

    private static readonly textFormat = TextFormat.shared;

    /** The Mac's OhmBrandPalette coral, the practice's split ring. */
    public static readonly coral: BrandColor = {
        red: brand.coral[0] / 255,
        green: brand.coral[1] / 255,
        blue: brand.coral[2] / 255,
        alpha: 1,
    };

    /** The three traffic-light dots drawn in the practice window's chrome bar. */
    public static readonly chromeDots: readonly string[] = [
        `rgb(${brand.coral.join(" ")})`,
        `rgb(${brand.butter.join(" ")})`,
        `rgb(${brand.sage.join(" ")})`,
    ];

    // #endregion

    // #region Variables

    private keptWidth: number | null = null;

    /** The practice session this window presents. */
    public readonly practice: PracticeSession;

    /** The practice's own session. */
    public readonly session: Session;

    /** Browsing actions bound to the practice session. */
    public readonly browsing: Browsing;

    /** The practice window's sidebar, which its menus rename, select and ask in. */
    public readonly sidebar: WindowSidebar;

    /** The practice sidebar's menus. */
    public readonly menus: SidebarMenus;

    /** What the practice sidebar asks, such as before a folder goes, over the practice window as over a real one. */
    public readonly questions: WindowQuestions;

    /** Practice-window chrome and document labels from the core. */
    public readonly windowTitle: string = GuideLabel.practiceWindowTitle.text;
    public readonly brandName: string = GuideLabel.brandName.text;
    public readonly spaceTitle: string = GuideLabel.practiceSpaceTitle.text;
    public readonly spaceSubtitle: string = GuideLabel.practiceSpaceSubtitle.text;
    public readonly clearedTitle: string = GuideLabel.openTabsClearedTitle.text;
    public readonly clearedDetail: string = GuideLabel.openTabsClearedDetail.text;
    public readonly splitPromptTitle: string = GuideLabel.splitPromptTitle.text;
    public readonly splitPromptDetail: string = GuideLabel.splitPromptDetail.text;
    public readonly makeSplitAction: PracticeAction = PracticeAction.splitExampleTabs;
    public readonly splitRearrangeTitle: string = GuideLabel.splitRearrangeTitle.text;
    public readonly splitRearrangeDetail: string;
    public readonly moveLeftTitle: string = GuideLabel.moveLeft.text;
    public readonly moveRightTitle: string = GuideLabel.moveRight.text;
    public readonly splitFocusTitle: string = GuideLabel.splitFocusTitle.text;
    public readonly splitFocusDetail: string = GuideLabel.splitFocusDetail.text;
    public readonly focusThisCardTitle: string = GuideLabel.focusThisCard.text;
    public readonly splitHoverNote: string = GuideLabel.splitHoverNote.text;

    /** Empty page map passed to the sidebar, since practice pages never load. */
    public readonly emptyPages: ReadonlyMap<string, never> = new Map<string, never>();

    /** The practice Space as the core holds it. */
    public get space(): SpaceState | undefined {
        this.session.coreVersion;
        return this.practice.space;
    }

    /** The practice window as the core holds it. */
    public get window(): WindowState | undefined {
        this.session.coreVersion;
        return this.practice.window;
    }

    /** The tab currently shown in the practice window. */
    public get shownTabId(): string | null {
        this.session.coreVersion;
        return this.practice.shownTabId;
    }

    /** Shown tabs per Space for the practice window. */
    public get shownTabs(): ReadonlyMap<string, string> {
        const practiceWindow = this.window;
        return new Map(
            practiceWindow?.shownTabs.flatMap((shown) =>
                shown.tabId ? [[shown.spaceId, shown.tabId] as const] : [],
            ) ?? [],
        );
    }

    /** The cards the practice window currently shows. */
    public get cards(): SpaceCards {
        this.session.coreVersion;
        return this.practice.cards;
    }

    /** Whether the Split View practice card still awaits a second tab. */
    public get needsSecondSplitCard(): boolean {
        return this.cards.tabIds.length < 2;
    }

    /** Whether every open tab has been cleared and no card is shown. */
    public get showsClearedState(): boolean {
        return this.cards.tabIds.length === 0;
    }

    /** Formatted shortcut hint for moving a focused split card, or null if unbound. */
    public get moveShortcutText(): string | null {
        return this.shortcutPairText(
            ShortcutCommand.moveSplitCardLeft,
            ShortcutCommand.moveSplitCardRight,
            GuideLabel.splitMoveShortcut.text,
        );
    }

    /** Formatted shortcut hint for focusing adjacent split cards, or null if unbound. */
    public get focusShortcutText(): string | null {
        return this.shortcutPairText(
            ShortcutCommand.focusPreviousSplitCard,
            ShortcutCommand.focusNextSplitCard,
            GuideLabel.splitFocusShortcut.text,
        );
    }

    // #endregion

    // #region Constructors

    /** The practice window over `practice`, whose menus open on `layer`. */
    public constructor(practice: PracticeSession, layer: MenuLayer) {
        this.practice = practice;
        this.session = practice.session;
        this.browsing = new Browsing(this.session);
        this.splitRearrangeDetail = this.session.platform.dragsSplitCards
            ? GuideLabel.splitRearrangeDetailWithDrag.text
            : GuideLabel.splitRearrangeDetail.text;
        this.questions = new WindowQuestions(this.session);
        this.sidebar = new WindowSidebar(
            this.session,
            new WindowContents(this.session),
            new HeldModifiers(),
            this.questions,
        );
        const context = new SidebarCommandContext(this.session, this.sidebar);
        this.menus = new SidebarMenus(this.session, this.sidebar, new CoreMenuPresenter(this.session, context, layer));
        const performer = new PracticeActionPerformer(this.sidebar, new WindowClipboard(this.session.shell));
        $effect(() =>
            this.session.core.state.platformActions.attach(this.session.windowId, performer, PracticeWindowModel.focus),
        );
    }

    // #endregion

    // #region Actions - Layout

    /** Whether the practice window has room for both sidebar and document area. */
    public isRoomy(width: number): boolean {
        return width >= 620;
    }

    /** Sidebar column width when docked beside the document area, or null when full width. */
    public sidebarWidth(width: number, chapter: GuideChapter): number | null {
        return this.isRoomy(width) ? (chapter.showsSplit ? 220 : 285) : null;
    }

    /** Kept width while the sidebar grows to fill a narrow window. */
    public columnWidth(width: number, chapter: GuideChapter): number | null {
        const next = this.sidebarWidth(width, chapter);
        if (next !== null) this.keptWidth = next;
        return this.keptWidth;
    }

    /** CSS width style for the sidebar column. */
    public columnWidthStyle(width: number, chapter: GuideChapter): string | undefined {
        const resolved = this.columnWidth(width, chapter);
        return resolved === null ? undefined : `${resolved}px`;
    }

    /** CSS flex-grow value for the sidebar column. */
    public columnFlexGrow(width: number, chapter: GuideChapter): number {
        return this.sidebarWidth(width, chapter) === null ? 1 : 0;
    }

    /** Whether the document area is visible at `width` for `chapter`. */
    public showsDocumentArea(width: number, chapter: GuideChapter): boolean {
        return this.isRoomy(width) || chapter.showsSplit;
    }

    // #endregion

    // #region Actions - Documents and Cards

    /** The core sample document for `tab`. */
    public documentFor(tab: TabState): PracticeDocument {
        return this.practice.documentFor(tab);
    }

    /** Whether `tab` shows the Split View rearrange card when two cards are open. */
    public showsSplitRearrange(tab: TabState): boolean {
        return this.documentFor(tab).showsSplitRearrange;
    }

    /** Lines of `doc.detail`, split on newlines. */
    public detailLines(doc: PracticeDocument): readonly string[] {
        return doc.detail ? doc.detail.split("\n") : [];
    }

    /** Footer label on a practice document for `chapter`. */
    public documentLabel(chapter: GuideChapter): string {
        return chapter.showsSplit ? GuideLabel.splitViewPracticeLabel.text : GuideLabel.examplePageLabel.text;
    }

    /** Looks up `tabId` inside `space`. */
    public tabIn(space: SpaceState, tabId: string): TabState | undefined {
        return space.tabs.find((candidate) => candidate.id === tabId);
    }

    /** Whether `tabId` can move `offset` places in its split. */
    public canMove(tabId: string, offset: number): boolean {
        this.session.coreVersion;
        return this.practice.canMove(tabId, offset);
    }

    // #endregion

    // #region Actions - Interactions

    /** Focuses `tabId` directly from a document click. */
    public focusTab(tabId: string): void {
        this.practice.focus(tabId);
    }

    /** Focuses `tabId` from a button inside a card without bubbling to the card click. */
    public focusCard(event: MouseEvent, tabId: string): void {
        event.stopPropagation();
        this.practice.focus(tabId);
    }

    /** Focuses a split column when keyboard navigation changes focus. */
    public focusColumn(tabId: string, byPointer: boolean): void {
        if (!byPointer) this.practice.focus(tabId);
    }

    /** Joins the example tabs into a Split View through the core. */
    public makeSplit(event: MouseEvent): void {
        event.stopPropagation();
        this.practice.perform(PracticeAction.splitExampleTabs);
    }

    /** Moves `tabId` by `offset` places in its split without bubbling to the card click. */
    public moveCard(event: MouseEvent, tabId: string, offset: number): void {
        event.stopPropagation();
        void this.practice.move(tabId, offset);
    }

    /** Dismisses an answered sidebar dialog. */
    public finishDialog(): void {
        this.sidebar.answered();
    }

    /** Practice sidebars stay docked and ignore dock toggles. */
    public ignoreDockToggle(): void {}

    private shortcutPairText(left: ShortcutCommand, right: ShortcutCommand, template: string): string | null {
        this.session.coreVersion;
        const bindings = this.session.core.state.shortcuts?.bindings ?? [];
        const firstKeys = bindings.find((binding) => binding.command === left)?.keys;
        const secondKeys = bindings.find((binding) => binding.command === right)?.keys;
        if (!firstKeys || !secondKeys) return null;
        return PracticeWindowModel.textFormat.format(template, [
            new ShortcutKeys(firstKeys).text,
            new ShortcutKeys(secondKeys).text,
        ]);
    }

    // #endregion
}
