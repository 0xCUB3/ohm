import {
    CloseWindow,
    CloseWorkspace,
    type GuideLesson,
    MoveSplitMember,
    OpenTab,
    OpenWindow,
    OpenWorkspace,
    PerformPracticeAction,
    type PracticeAction,
    PracticeDocument,
    PracticeLessons,
    PracticeTab,
    ShowTab,
    type SpaceState,
    TabPlacement,
    type TabState,
    type WindowState,
    WorkspaceKind,
} from "@ohm/contracts";

import { CoreAnswer } from "../core/CoreAnswer.svelte";
import { PreparedAnswer } from "../core/PreparedAnswer";
import { Session } from "../Session";
import { SpaceCards } from "../shell/SpaceCards";
import { SpacePaints } from "../spaces/SpacePaints.svelte";
import { TabIconImages } from "../TabIconImages";

/**
 * The Getting Started practice, as the Mac's BrowserGettingStartedPractice:
 * a practice workspace, which starts from the core's practice Space and keeps
 * nothing, shown in a window of its own. Practice lesson actions run through
 * `PerformPracticeAction`, and lesson completion comes from `PracticeLessons`,
 * prepared before the practice window first draws.
 */
export class PracticeSession {
    // #region Static Variables

    /** The marks the practice's tabs wear, shared with the Mac, by asset name. */
    private static readonly artwork: Readonly<Record<string, string>> = Object.fromEntries(
        Object.entries(
            import.meta.glob<string>("../../../../../OhmShared/Resources/GettingStartedLogos.xcassets/*/*.svg", {
                eager: true,
                query: "?url",
                import: "default",
            }),
        ).map(([path, url]) => [
            path
                .split("/")
                .at(-2)
                ?.replace(/\.imageset$/, "") ?? "",
            url,
        ]),
    );

    // #endregion

    // #region Variables

    /** The practice's own session: its workspace and window, through the window's core. */
    public readonly session: Session;

    private readonly progress: CoreAnswer<PracticeLessons>;
    private readonly stopProgress: () => void;

    /** The practice Space as the core holds it: the practice workspace's one Space. */
    public get space(): SpaceState | undefined {
        return PracticeSession.spaceOf(this.session);
    }

    /** The practice window as the core holds it. */
    public get window(): WindowState | undefined {
        return this.session.core.state.windows.get(this.session.windowId);
    }

    /** The tab the practice window shows, if any. */
    public get shownTabId(): string | null {
        const window = this.window;
        return window?.shownTabs.find((shown) => shown.spaceId === window.shownSpaceId)?.tabId ?? null;
    }

    /** The cards the practice shows: the split the shown tab is in, or the shown tab alone, or none. */
    public get cards(): SpaceCards {
        return SpaceCards.inSpace(this.window, this.space?.id ?? "", this.shownTabId);
    }

    // #endregion

    // #region Constructors

    private constructor(session: Session, preparedProgress: PreparedAnswer<PracticeLessons> | null) {
        this.session = session;
        let answer!: CoreAnswer<PracticeLessons>;
        this.stopProgress = $effect.root(() => {
            answer = new CoreAnswer(
                session,
                () => PracticeLessons({ workspaceId: session.workspaceId }),
                preparedProgress,
            );
        });
        this.progress = answer;
    }

    // #endregion

    // #region Actions - Lifecycle

    /** Opens a new practice beside `base`'s workspace with its initial lesson progress prepared. */
    public static async open(base: Session): Promise<PracticeSession> {
        const existingWorkspaces = new Set(base.core.state.workspaces.keys());
        await base.core.send(OpenWorkspace({ kind: WorkspaceKind.practice, seed: null }));
        const workspaceId = [...base.core.state.workspaces.keys()].find((id) => !existingWorkspaces.has(id));
        if (!workspaceId) throw new Error("The core opened no practice workspace.");
        const windowId = crypto.randomUUID();
        const paints = new SpacePaints({
            core: base.core,
            shell: base.shell,
            appearance: base.appearance,
            workspaceId,
        });
        const session = new Session({
            installedBuild: null,
            core: base.core,
            platform: base.platform,
            appearance: base.appearance,
            faviconColors: base.faviconColors,
            paints,
            workspaceId,
            windowId,
            role: base.role,
            shellWindowId: base.shellWindowId,
            quick: null,
            engine: null,
            guests: base.guests,
            shell: base.shell,
            closing: { current: false },
            setup: { current: null },
            catalogs: base.catalogs,
        });
        try {
            await base.core.send(
                OpenWindow({
                    windowId,
                    workspaceId,
                    saved: false,
                    copyingWindowId: null,
                    showingSpaceId: null,
                    showingTabs: [],
                    restoresTabs: true,
                    hasScreen: true,
                }),
            );
            const [, preparedProgress] = await Promise.all([
                paints.whenReady(),
                PreparedAnswer.ask(base.core, PracticeLessons({ workspaceId })),
            ]);
            PracticeSession.registerTabs(PracticeSession.spaceOf(session));
            return new PracticeSession(session, preparedProgress);
        } catch (error) {
            await new PracticeSession(session, null).close();
            throw error;
        }
    }

    /** Gives the practice workspace its bundled site icons before any window draws its first frame. */
    public static registerTabs(space: SpaceState | undefined): void {
        for (const tab of space?.tabs ?? []) {
            const practiceTab = PracticeTab.all.find((candidate) => candidate.url === tab.url);
            if (!practiceTab) continue;
            const icon = PracticeSession.artwork[practiceTab.artwork];
            if (icon) TabIconImages.shared.bundled.set(tab.id, icon);
        }
    }

    /** Closes the practice, which leaves nothing behind. */
    public async close(): Promise<void> {
        this.stopProgress();
        for (const tab of this.space?.tabs ?? []) TabIconImages.shared.bundled.delete(tab.id);
        const { core, windowId, workspaceId } = this.session;
        this.session.paints.dispose();
        await core.send(CloseWindow({ windowId })).catch(() => undefined);
        await core.send(CloseWorkspace({ workspaceId })).catch(() => undefined);
    }

    private static spaceOf(session: Session): SpaceState | undefined {
        const workspace = session.core.state.workspaces.get(session.workspaceId);
        const first = workspace?.order[0];
        return first ? workspace.spaces.get(first) : undefined;
    }

    // #endregion

    // #region Actions - Practice

    /** Whether the core reports `lesson` completed in this practice Space. */
    public isDone(lesson: GuideLesson): boolean {
        return this.progress.current?.completed.includes(lesson) ?? false;
    }

    /** Runs `action` on the practice workspace through the core. */
    public perform(action: PracticeAction): void {
        void this.session.core.sendQuietly(
            PerformPracticeAction({
                workspaceId: this.session.workspaceId,
                windowId: this.session.windowId,
                action,
            }),
        );
    }

    /** The core sample document that `tab` displays in the practice window. */
    public documentFor(tab: TabState): PracticeDocument {
        return PracticeTab.all.find((candidate) => candidate.url === tab.url)?.document ?? PracticeDocument.trail;
    }

    /** Opens an example tab wearing its bundled icon, as the practice never loads pages. */
    public openExampleTab(): void {
        const space = this.space;
        if (!space) return;
        const example = PracticeTab.reading;
        const tabId = crypto.randomUUID();
        const icon = PracticeSession.artwork[example.artwork];
        if (icon) TabIconImages.shared.bundled.set(tabId, icon);
        void this.session.core.sendQuietly(
            OpenTab({
                workspaceId: this.session.workspaceId,
                windowId: this.session.windowId,
                spaceId: space.id,
                tabId,
                content: { address: example.url, view: null, title: example.title },
                placement: TabPlacement.current,
                afterTabId: null,
                shows: true,
                placesAsNewTab: false,
                savesInSavedFolder: false,
            }),
        );
    }

    /** Makes a card the focused one. */
    public focus(tabId: string): void {
        const space = this.space;
        if (space) {
            void this.session.core.sendQuietly(ShowTab({ windowId: this.session.windowId, spaceId: space.id, tabId }));
        }
    }

    /** Whether a split member can move `offset` places. */
    public canMove(tabId: string, offset: number): boolean {
        const { tabIds, groupId } = this.cards;
        const index = tabIds.indexOf(tabId);
        return groupId !== null && index >= 0 && index + offset >= 0 && index + offset < tabIds.length;
    }

    /** Focuses a split member and moves it `offset` places. */
    public async move(tabId: string, offset: number): Promise<void> {
        const space = this.space;
        const { groupId, tabIds } = this.cards;
        const index = tabIds.indexOf(tabId);
        if (!space || index < 0 || !this.canMove(tabId, offset)) return;
        await this.session.core.sendQuietly(ShowTab({ windowId: this.session.windowId, spaceId: space.id, tabId }));
        await this.session.core.sendQuietly(
            MoveSplitMember({
                workspaceId: this.session.workspaceId,
                spaceId: space.id,
                tabId,
                index: index + offset,
                expectedGroupId: groupId,
                expectedMembers: tabIds,
            }),
        );
    }

    // #endregion
}
