import {
    type AnswerOfQuery,
    type Change,
    type Intent,
    type PageState,
    type Query,
    type SitePermissionRecordState,
    type SpaceState,
    type WindowState,
} from "@ohm/contracts";

import type { Session } from "../Session";
import type { PromptSnapshotFixture } from "./PromptSnapshotFixture";
import type { SiteControlsSnapshotFixture } from "./SiteControlsSnapshotFixture";

// #region Types

/** The document's opt-in scene driver. */
interface SessionSnapshotHost {
    ohmSessionSnapshotFixture?: SessionSnapshotFixture;
    ohmPromptSnapshotFixture?: PromptSnapshotFixture;
}

// #endregion

/** Drives core actions and reads their results in the harness's isolated workspace. */
export class SessionSnapshotFixture {
    // #region Variables

    /** The workspace kept by the development window. */
    private readonly session: Session;

    /** The window that receives scene actions. */
    public get windowId(): string {
        return this.session.windowId;
    }

    /** The workspace that receives scene actions. */
    public get workspaceId(): string {
        return this.session.workspaceId;
    }

    // #endregion

    // #region Constructors

    /** Keeps the session private to the fixture. */
    private constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Binding

    /** Opens the scene driver only in a development window whose address requests it. */
    public static install(session: Session): void {
        (globalThis as SessionSnapshotHost).ohmSessionSnapshotFixture = new SessionSnapshotFixture(session);
    }

    // #endregion

    // #region Actions - Core

    /** Sends a scene's intent through the ordinary core client. */
    public send(intent: Intent): Promise<readonly Change[]> {
        return this.session.core.send(intent);
    }

    /** Drops the next intent selected by a scene so it can capture the state before navigation. */
    public skipNextIntent(matches: (intent: Intent) => boolean): void {
        const { core } = this.session;
        const send = core.send.bind(core);
        core.send = (intent: Intent): Promise<readonly Change[]> => {
            if (!matches(intent)) return send(intent);
            core.send = send;
            return Promise.resolve([]);
        };
    }

    /** Lets a scene change the arguments of one intent while still asking the real core. */
    public reviseNextIntent(revise: (intent: Intent) => Intent | undefined): void {
        const { core } = this.session;
        const send = core.send.bind(core);
        core.send = (intent: Intent): Promise<readonly Change[]> => {
            const revised = revise(intent);
            if (!revised) return send(intent);
            core.send = send;
            return send(revised);
        };
    }

    /** Lets a scene change the arguments of one question while still asking the real core. */
    public reviseNextQuestion(revise: <Q extends Query>(question: Q) => Q | undefined): void {
        const { core } = this.session;
        const query = core.query.bind(core);
        core.query = <Q extends Query>(question: Q): Promise<AnswerOfQuery<Q>> => {
            const revised = revise(question);
            if (!revised) return query(question);
            core.query = query;
            return query(revised);
        };
    }

    /** Supplies the current window record for a scene's actions. */
    public window(): WindowState | undefined {
        return this.session.core.state.windows.get(this.windowId);
    }

    /** Supplies page records from this window's workspace. */
    public pages(): readonly PageState[] {
        return [...this.session.core.state.pages.values()].filter((page) => page.workspaceId === this.workspaceId);
    }

    /** Finds the page that owns the identity, inside this workspace. */
    public page(pageId: string): PageState | undefined {
        const page = this.session.core.state.pages.get(pageId);
        return page?.workspaceId === this.workspaceId ? page : undefined;
    }

    /** Reads a Space of this workspace, including its appearance and profile. */
    public space(spaceId: string): SpaceState | undefined {
        return this.session.core.state.space(this.workspaceId, spaceId);
    }

    /** Lists the workspace's Spaces in the core's order. */
    public spaceOrder(): readonly string[] {
        return this.session.core.state.workspaces.get(this.workspaceId)?.order ?? [];
    }

    /** Identifies the private workspace in its boot scene. */
    public isPrivate(): boolean {
        return this.session.core.state.workspaces.get(this.workspaceId)?.kind.isPrivate ?? false;
    }

    /** Reads the saved site permissions of a Space in this workspace. */
    public sitePermissions(spaceId: string): readonly SitePermissionRecordState[] {
        return this.space(spaceId) ? (this.session.core.state.sitePermissions.get(spaceId) ?? []) : [];
    }

    // #endregion

    // #region Actions - Prompts

    /** Identifies the tab whose page owns the prompt in this workspace. */
    public promptTab(promptId: string): { pageId: string; tabId: string; spaceId: string } {
        const prompt = this.session.core.state.prompts.get(promptId);
        const page = prompt && this.page(prompt.pageId);
        if (!page?.tabId) throw new Error("The requesting tab is missing.");
        return { pageId: page.id, tabId: page.tabId, spaceId: page.spaceId };
    }

    /** Interrupts the current engine question with the fixture's local sheet. */
    public interruptSheet(): void {
        this.prompts().interruptSheet(this.session);
    }

    /** Resolves the fixture's local sheet so the engine question may return. */
    public resumeSheet(): void {
        this.prompts().resumeSheet(this.session);
    }

    /** Opens the install review a listing would request. */
    public storeInstall(pageId: string, extensionId: string): void {
        this.prompts().storeInstall(this.session, pageId, extensionId);
    }

    /** Opens the removal confirmation a listing would request. */
    public storeRemoval(pageId: string, extensionId: string): void {
        this.prompts().storeRemoval(this.session, pageId, extensionId);
    }

    /** Opens the install review from Settings in the given Space. */
    public settingsInstall(spaceId: string, extensionId: string): Promise<void> {
        return this.prompts().settingsInstall(this.session, spaceId, extensionId);
    }

    /** Deletes a review scene's temporary Space and shows the Space the scene started in. */
    public removeReviewSpace(spaceId: string, originalSpaceId: string): Promise<void> {
        return this.prompts().removeReviewSpace(this.session, spaceId, originalSpaceId);
    }

    /** The prompt fixture installed for the scene that makes the request. */
    private prompts(): PromptSnapshotFixture {
        const fixture = (globalThis as SessionSnapshotHost).ohmPromptSnapshotFixture;
        if (!fixture) throw new Error("The scene requires the prompt snapshot fixture.");
        return fixture;
    }

    // #endregion

    // #region Actions - Site controls

    /** Whether the session requested simulated site controls. */
    public hasSiteControls(): boolean {
        return this.session.engine?.siteControlsSnapshot !== undefined;
    }

    /** Marks a document as having a certificate chain to show. */
    public certify(address: string): void {
        this.siteControls().certify(address);
    }

    /** Counts reload requests the simulated engine received. */
    public reloadCount(pageId: string): number {
        return this.siteControls().reloadCount(pageId);
    }

    /** Delivers a blocked popup presentation for a page. */
    public blockPopup(pageId: string): Promise<void> {
        return this.siteControls().blockPopup(this.session, pageId);
    }

    /** Makes the next pop-up allowance present a stale document to the core. */
    public refuseNextPopupSave(pageId: string): void {
        this.siteControls().refuseNextPopupSave(this.session, pageId);
    }

    /** Reads whether the rejected allowance left the engine's pop-up requests unchanged. */
    public refusedPopupSaveStayedLocal(pageId: string): boolean | undefined {
        return this.siteControls().refusedPopupSaveStayedLocal(pageId);
    }

    /** Sends a navigation directly through the simulated engine. */
    public navigate(pageId: string, address: string): Promise<void> {
        return this.siteControls().navigate(pageId, address);
    }

    /** Counts permission writes and attempts to open blocked popups. */
    public popupRequests(pageId: string): ReturnType<SiteControlsSnapshotFixture["popupRequests"]> {
        return this.siteControls().popupRequests(pageId);
    }

    /** Verifies that a listing action is stale after the document moves to another listing. */
    public skipsMovedListing(pageId: string, first: string, next: string): Promise<boolean> {
        return this.siteControls().skipsMovedListing(this.session, pageId, first, next);
    }

    /** The stand-in installed for Site Controls scenes. */
    private siteControls(): SiteControlsSnapshotFixture {
        const fixture = this.session.engine?.siteControlsSnapshot;
        if (!fixture) throw new Error("The scene requires the Site Controls snapshot fixture.");
        return fixture;
    }

    // #endregion
}
