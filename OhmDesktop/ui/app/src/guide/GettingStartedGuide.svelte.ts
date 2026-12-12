import {
    GuideChapter,
    GuideLabel,
    GuideLesson,
    NativeView,
    OpenTab,
    PracticeAction,
    ShowTab,
    TabPlacement,
    TabSurface,
} from "@ohm/contracts";

import { residentNativeTabs } from "../native-tabs";
import type { Session } from "../Session";
import { PracticeSession } from "./PracticeSession.svelte";

/**
 * One guide tab's state, as the Mac's BrowserGettingStartedState lives for its
 * native tab: the practice session, and the chapter and lesson open. It
 * outlives the view, so the guide comes back as it was left when its tab shows
 * again, and closes, practice and all, once the tab leaves the workspace.
 */
export class GettingStartedGuide {
    // #region Static Variables

    /** The guide each guide tab shows, by tab id, while the tab stays in its workspace. */
    private static readonly guides = new Map<string, GettingStartedGuide>();

    /** Stable test identifiers for practice lesson actions. */
    private static readonly actionTestIds: ReadonlyMap<PracticeAction, string> = new Map<PracticeAction, string>([
        [PracticeAction.pinMail, "guide-pin"],
        [PracticeAction.saveTrail, "guide-save"],
        [PracticeAction.addFolder, "guide-add-folder"],
        [PracticeAction.nestFolder, "guide-nest-folder"],
        [PracticeAction.splitExampleTabs, "guide-make-split"],
    ]);

    // #endregion

    // #region Variables

    private readonly base: Session;
    private opening = 0;
    private pending = Promise.resolve();
    private closed = false;
    private stopWatchingTab: (() => void) | null = null;

    /** The live practice session, or null before the first one finishes opening. */
    public practice = $state.raw<PracticeSession | null>(null);

    /** The chapter currently open in the guide. */
    public chapter = $state.raw<GuideChapter>(GuideChapter.tabs);

    /** The tabs-chapter lesson currently open in the guide. */
    public lesson = $state.raw<GuideLesson>(GuideLesson.pin);

    /** Every chapter, in the order the core lists them. */
    public readonly chapters: readonly GuideChapter[] = GuideChapter.all;

    /** Total number of lessons in the tabs chapter. */
    public readonly lessonsCount: number = GuideLesson.all.length;

    /** Guide masthead title from the core. */
    public readonly title: string = GuideLabel.title.text;

    /** Masthead reset button title from the core. */
    public readonly resetPracticeTitle: string = GuideLabel.resetPractice.text;

    /** Accessible name for the chapter picker tablist. */
    public readonly chaptersLabel: string = GuideLabel.chapters.text;

    /** Lesson eyebrow label from the core. */
    public readonly tryItLabel: string = GuideLabel.tryIt.text;

    /** Footer button label for advancing to the next chapter. */
    public readonly nextChapterTitle: string = GuideLabel.nextChapter.text;

    /** Footer note explaining that practice edits stay in the example Space. */
    public readonly footerNote: string;

    /** Footer note on the final chapter explaining where the guide stays. */
    public readonly staysInSavedTabsNote: string = GuideLabel.staysInSavedTabs.text;

    /** The chapter after the current one, if any. */
    public get nextChapter(): GuideChapter | null {
        return GuideChapter.named(this.chapter.nextName) ?? null;
    }

    /** The lesson after the current one, if any. */
    public get nextLesson(): GuideLesson | null {
        return GuideLesson.named(this.lesson.nextName) ?? null;
    }

    /** Title of the current lesson for this platform. */
    public get lessonTitle(): string {
        return this.base.platform.usesTouchGuide ? this.lesson.touchTitle : this.lesson.title;
    }

    /** Description of the current lesson for this platform. */
    public get lessonDetail(): string {
        if (this.base.platform.usesTouchGuide) return this.lesson.touchDetail;
        if (this.base.platform.usesOptionKey) return this.lesson.detail;
        return this.lesson.altKeyDetail ?? this.lesson.detail;
    }

    /** Action buttons for the current lesson on this platform. */
    public get lessonActions(): readonly PracticeAction[] {
        return this.base.platform.usesTouchGuide ? this.lesson.touchActions : this.lesson.actions;
    }

    /** Whether the current lesson's action buttons group side-by-side inside one container. */
    public get groupsLessonActions(): boolean {
        return this.lessonActions.length > 1;
    }

    /** Hint shown instead of action buttons on this platform, or null. */
    public get lessonHint(): string | null {
        return this.base.platform.usesTouchGuide ? null : this.lesson.pointerHint;
    }

    /** Button label for advancing past the current lesson. */
    public get nextLessonTitle(): string {
        return this.nextLesson ? GuideLabel.next.text : GuideLabel.trySplitView.text;
    }

    // #endregion

    // #region Constructors

    public constructor(base: Session) {
        this.base = base;
        this.footerNote = base.platform.usesTouchGuide
            ? GuideLabel.touchPracticeIsolationNote.text
            : GuideLabel.practiceIsolationNote.text;
        void this.openPractice();
    }

    // #endregion

    // #region Actions - Lookup and Opening

    /** The guide `tabId` shows, created the first time the tab renders and closed once the tab leaves. */
    public static forTab(session: Session, tabId: string): GettingStartedGuide {
        const known = GettingStartedGuide.guides.get(tabId);
        if (known) return known;
        const guide = new GettingStartedGuide(session);
        GettingStartedGuide.guides.set(tabId, guide);
        residentNativeTabs.add(tabId);
        guide.stopWatchingTab = session.core.state.subscribe(() => {
            const workspace = session.core.state.workspaces.get(session.workspaceId);
            const holds =
                workspace && [...workspace.spaces.values()].some((space) => space.tabs.some((tab) => tab.id === tabId));
            if (!holds) GettingStartedGuide.release(tabId);
        });
        return guide;
    }

    /** Releases the guide and its practice session when the tab is put away or removed. */
    public static release(tabId: string): void {
        const guide = GettingStartedGuide.guides.get(tabId);
        if (!guide) return;
        guide.stopWatchingTab?.();
        GettingStartedGuide.guides.delete(tabId);
        residentNativeTabs.delete(tabId);
        guide.close();
    }

    /**
     * Opens the Getting Started guide in `spaceId`, as the Mac's finished Setup
     * does: the guide tab the Space already keeps, or a new one among its saved
     * tabs, shown in the window. A private window opens none.
     */
    public static async open(session: Session, spaceId: string): Promise<void> {
        const workspace = session.core.state.workspaces.get(session.workspaceId);
        const space = workspace?.spaces.get(spaceId);
        if (!space || workspace?.kind.isPrivate) return;
        const existing = space.tabs.find(
            (tab) => tab.surface === TabSurface.nativeView && tab.nativeView === NativeView.gettingStarted,
        );
        await session.core
            .send(
                existing
                    ? ShowTab({ windowId: session.windowId, spaceId, tabId: existing.id })
                    : OpenTab({
                          workspaceId: session.workspaceId,
                          windowId: session.windowId,
                          spaceId,
                          tabId: crypto.randomUUID(),
                          content: { address: null, view: NativeView.gettingStarted, title: null },
                          placement: TabPlacement.saved,
                          afterTabId: null,
                          shows: true,
                          placesAsNewTab: false,
                          savesInSavedFolder: false,
                      }),
            )
            .catch(() => undefined);
    }

    // #endregion

    // #region Actions - Presentation

    /** Whether `option` is the currently selected chapter. */
    public isSelectedChapter(option: GuideChapter): boolean {
        return option === this.chapter;
    }

    /** Two-digit chapter number label for `option`. */
    public chapterNumberText(option: GuideChapter): string {
        return String(option.number).padStart(2, "0");
    }

    /** Platform-appropriate title for `action`. */
    public actionTitle(action: PracticeAction): string {
        return this.base.platform.usesTouchGuide ? action.touchTitle : action.title;
    }

    /** Platform-appropriate SF Symbol for `action`. */
    public actionSymbol(action: PracticeAction): string {
        return this.base.platform.usesTouchGuide ? action.touchSymbol : action.symbol;
    }

    /** Stable test identifier for `action`. */
    public actionTestId(action: PracticeAction): string {
        return GettingStartedGuide.actionTestIds.get(action) ?? `guide-${action.name}`;
    }

    // #endregion

    // #region Actions - Navigation and Practice

    /** Starts the practice over and returns to the first lesson. */
    public reset(): void {
        void this.openPractice();
        this.lesson = GuideLesson.pin;
    }

    /** Opens `chapter`; arriving at a Split View chapter starts the practice over. */
    public chooseChapter(chapter: GuideChapter): void {
        if (chapter.showsSplit && chapter !== this.chapter) void this.openPractice();
        this.chapter = chapter;
    }

    /** Advances to the chapter following the current one, if any. */
    public advanceChapter(): void {
        if (this.nextChapter) this.chooseChapter(this.nextChapter);
    }

    /** Advances to the next lesson, or to the chapter after the last lesson. */
    public advanceLesson(): void {
        if (this.nextLesson) {
            this.lesson = this.nextLesson;
            return;
        }
        if (this.lesson.nextChapter) this.chooseChapter(this.lesson.nextChapter);
    }

    /** Runs `action` against the active practice session. */
    public perform(action: PracticeAction): void {
        this.practice?.perform(action);
    }

    /** Closes the guide and its practice session. */
    public close(): void {
        this.closed = true;
        void this.practice?.close();
        this.practice = null;
    }

    private openPractice(): Promise<void> {
        const attempt = ++this.opening;
        this.pending = this.pending.then(() => this.replacePractice(attempt));
        return this.pending;
    }

    private async replacePractice(attempt: number): Promise<void> {
        if (this.closed || attempt !== this.opening) return;
        const opened = await PracticeSession.open(this.base).catch(() => null);
        if (!opened) return;
        if (this.closed || attempt !== this.opening) {
            await opened.close();
            return;
        }
        const previous = this.practice;
        this.practice = opened;
        await previous?.close();
    }

    // #endregion
}
