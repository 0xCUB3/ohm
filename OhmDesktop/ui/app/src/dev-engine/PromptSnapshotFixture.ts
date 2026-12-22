import {
    type ApproveEngineDownload,
    AuthenticationChallenged,
    AuthenticationScheme,
    BeginDeletingSpace,
    type CancelEngineDownload,
    type DownloadExtension,
    type EngineCommand,
    EngineCommandResponder,
    type EngineDownload,
    EngineDownloadChanged,
    EngineDownloadDestinationRequested,
    EngineDownloadState,
    EngineDownloadWarning,
    ExtensionDownloaded,
    ExtensionInstalled,
    ExtensionInstallFailed,
    ExtensionInstallFailure,
    ExtensionInstallRequested,
    ExtensionsListed,
    type InstallExtensionPackage,
    JavaScriptDialogKind,
    PermissionRequested,
    PromptWithdrawn,
    ScriptDialogOpened,
    type SettleAuthentication,
    type SettleDownloadDestination,
    type SettleExtensionInstall,
    type SettlePermission,
    type SettleScriptDialog,
    ShowSpace,
    SitePermission,
    StoreInstallRequested,
    StoreRemovalRequested,
} from "@ohm/contracts";
import type { EngineBindingHandler, RegisteredEngine } from "@ohm/core-client";

import { ExtensionStore } from "../ExtensionStore";
import type { Session } from "../Session";
import { IntentQuestion } from "../shell/questions/IntentQuestion";
import { WindowQuestions } from "../shell/questions/WindowQuestions.svelte";
import { SpaceErasure } from "../spaces/SpaceErasure";
import type { DevEngine } from "./DevEngine";

// #region Types

interface PromptSnapshotFixtureHost {
    ohmPromptSnapshotFixture?: PromptSnapshotFixture;
}

interface AuthenticationSettlement {
    count: number;
    submitted: boolean;
}

interface ScriptSettlement {
    count: number;
    accepted: boolean;
}

interface PermissionSettlement {
    count: number;
    grants: boolean;
    remembers: boolean;
}

/** An extension install the core asked the engine for, which the fixture moves on step by step. */
interface FixtureInstall {
    readonly installId: string;
    readonly profileId: string;
    readonly extensionId: string;
}

interface ConsentSettlement {
    count: number;
    accepted: boolean;
    withholds: boolean;
}

/** A download the fixture reported, which its later reports and the engine's replies name. */
interface FixtureDownload {
    readonly report: EngineDownload;
    approvals: number;
    cancellations: number;
}

// #endregion

/** Emits offline engine events and observes settlements for the desktop snapshot harness. */
export class PromptSnapshotFixture
    extends EngineCommandResponder<void, boolean | void>
    implements EngineBindingHandler
{
    // #region Variables

    private readonly development: DevEngine;
    private engine: RegisteredEngine | undefined;
    private readonly authentication: Map<string, AuthenticationSettlement>;
    private readonly scripts: Map<string, ScriptSettlement>;
    private readonly permissions: Map<string, PermissionSettlement>;
    /** How many destination replies each destination question had, keeping no path. */
    private readonly destinations: Map<string, number>;
    private readonly downloads: Map<string, FixtureDownload>;
    /** The install the core last asked for, which the engine holds until the fixture moves it on. */
    private install: FixtureInstall | null;
    private readonly consents: Map<string, ConsentSettlement>;

    private get registered(): RegisteredEngine {
        if (!this.engine) throw new Error("The development engine has received no commands.");
        return this.engine;
    }

    // #endregion

    // #region Constructors

    private constructor(development: DevEngine) {
        super();
        this.development = development;
        this.engine = undefined;
        this.authentication = new Map();
        this.scripts = new Map();
        this.permissions = new Map();
        this.destinations = new Map();
        this.downloads = new Map();
        this.install = null;
        this.consents = new Map();
    }

    // #endregion

    // #region Actions - Binding

    /** Exposes the fixture in the harness session that requested it. */
    public static install(development: DevEngine): PromptSnapshotFixture {
        const host = globalThis as PromptSnapshotFixtureHost;
        return (host.ohmPromptSnapshotFixture = new PromptSnapshotFixture(development));
    }

    /** Runs the usual development command and observes the prompt settlements. */
    public run(command: EngineCommand, engine: RegisteredEngine): void {
        this.engine = engine;
        // An install's download and package go to the fixture, which moves them on as a scene asks.
        if (this.respond(command) === true) return;
        this.development.run(command, engine);
    }

    /** Counts the engine's sign-in replies without retaining either credential field. */
    public override settleAuthentication(command: SettleAuthentication): void {
        const count = (this.authentication.get(command.promptId)?.count ?? 0) + 1;
        this.authentication.set(command.promptId, { count, submitted: command.credential !== null });
    }

    /** Counts the engine's script replies and records whether the dialog was accepted. */
    public override settleScriptDialog(command: SettleScriptDialog): void {
        const count = (this.scripts.get(command.promptId)?.count ?? 0) + 1;
        this.scripts.set(command.promptId, { count, accepted: command.accepted });
    }

    /** Counts the engine's permission replies and records what each granted and remembered. */
    public override settlePermission(command: SettlePermission): void {
        const count = (this.permissions.get(command.promptId)?.count ?? 0) + 1;
        this.permissions.set(command.promptId, { count, grants: command.grants, remembers: command.remembers });
    }

    /** Counts the engine's destination replies without retaining the path. */
    public override settleDownloadDestination(command: SettleDownloadDestination): void {
        this.destinations.set(command.promptId, (this.destinations.get(command.promptId) ?? 0) + 1);
    }

    /** Counts the core's approvals of a download the engine warned about. */
    public override approveEngineDownload(command: ApproveEngineDownload): void {
        const download = this.downloads.get(command.downloadId);
        if (download) download.approvals += 1;
    }

    /** Counts the core's cancellations of a fixture download. */
    public override cancelEngineDownload(command: CancelEngineDownload): void {
        const download = this.downloads.get(command.downloadId);
        if (download) download.cancellations += 1;
    }

    /** Holds the install's download, which the fixture reports arriving when a scene asks. */
    public override downloadExtension(command: DownloadExtension): boolean {
        this.install = { installId: command.installId, profileId: command.profileId, extensionId: command.extensionId };
        return true;
    }

    /** Holds the install's package going in, which the fixture reports done when a scene asks. */
    public override installExtensionPackage(command: InstallExtensionPackage): boolean {
        return command.installId === this.install?.installId;
    }

    /** Counts the engine's consent replies and records what each chose. */
    public override settleExtensionInstall(command: SettleExtensionInstall): void {
        const count = (this.consents.get(command.promptId)?.count ?? 0) + 1;
        this.consents.set(command.promptId, {
            count,
            accepted: command.accepted,
            withholds: command.withholdsSiteAccess,
        });
    }

    /** Reports whether the core settled a consent exactly once as expected. */
    public consented(promptId: string, accepted: boolean, withholds: boolean): boolean {
        const answer = this.consents.get(promptId);
        return answer?.count === 1 && answer.accepted === accepted && answer.withholds === withholds;
    }

    /** Reports whether the core settled a permission request exactly once as expected. */
    public permitted(promptId: string, grants: boolean, remembers: boolean): boolean {
        const answer = this.permissions.get(promptId);
        return answer?.count === 1 && answer.grants === grants && answer.remembers === remembers;
    }

    /** Reports how many replies the core sent a permission request. */
    public permissionReplies(promptId: string): number {
        return this.permissions.get(promptId)?.count ?? 0;
    }

    /** Reports how many destination replies a destination question had. */
    public destinationReplies(promptId: string): number {
        return this.destinations.get(promptId) ?? 0;
    }

    /** Reports how many approvals and cancellations the core sent for a fixture download. */
    public downloadReplies(downloadId: string): { readonly approvals: number; readonly cancellations: number } {
        const download = this.downloads.get(downloadId);
        return { approvals: download?.approvals ?? 0, cancellations: download?.cancellations ?? 0 };
    }

    /** Reports whether the core settled a sign-in exactly once with a credential. */
    public signedIn(promptId: string): boolean {
        const answer = this.authentication.get(promptId);
        return answer?.count === 1 && answer.submitted;
    }

    /** Reports whether the core settled a sign-in exactly once with no credential. */
    public signInDeclined(promptId: string): boolean {
        const answer = this.authentication.get(promptId);
        return answer?.count === 1 && !answer.submitted;
    }

    /** Reports whether the core settled a script dialog exactly once with the expected answer. */
    public answered(promptId: string, accepted: boolean): boolean {
        const answer = this.scripts.get(promptId);
        return answer?.count === 1 && answer.accepted === accepted;
    }

    // #endregion

    // #region Actions - Prompts

    /** Opens a script alert for a live page. */
    public alert(pageId: string, sourceUrl: string): Promise<string> {
        return this.script(pageId, sourceUrl, JavaScriptDialogKind.Alert, "Your draft is ready.");
    }

    /** Opens a script confirmation for a live page. */
    public confirm(pageId: string, sourceUrl: string): Promise<string> {
        return this.script(pageId, sourceUrl, JavaScriptDialogKind.Confirm, "Send this draft?");
    }

    /** Opens a script question with an editable default answer. */
    public text(pageId: string, sourceUrl: string): Promise<string> {
        return this.script(pageId, sourceUrl, JavaScriptDialogKind.Prompt, "Name this draft.", "Meeting notes");
    }

    /** Opens the script question that asks whether to leave a page. */
    public beforeUnload(pageId: string, sourceUrl: string): Promise<string> {
        return this.script(pageId, sourceUrl, JavaScriptDialogKind.BeforeUnload, "");
    }

    /** Reports a Basic HTTP authentication challenge from the page's origin. */
    public async signIn(pageId: string, sourceUrl: string): Promise<string> {
        const promptId = crypto.randomUUID();
        const source = new URL(sourceUrl);
        await this.registered.report(
            AuthenticationChallenged({
                promptId,
                pageId,
                question: {
                    url: sourceUrl,
                    host: source.hostname,
                    port: source.port ? Number(source.port) : 443,
                    realm: "Draft Library",
                    scheme: AuthenticationScheme.Basic,
                    isProxy: false,
                    previousFailures: 0,
                },
            }),
        );
        return promptId;
    }

    /** Reports a camera request from the top frame or a different origin inside it. */
    public camera(pageId: string, topHost: string, requestHost: string): Promise<string> {
        return this.permission(pageId, topHost, requestHost, SitePermission.camera, 443);
    }

    /** Reports the longest question Windows offers, from a long child origin with its own port. */
    public cameraAndMicrophone(pageId: string, topHost: string, requestHost: string): Promise<string> {
        return this.permission(pageId, topHost, requestHost, SitePermission.cameraAndMicrophone, 8443);
    }

    /** Reports the request as the engine supplies it, from inside the top-level origin. */
    private async permission(
        pageId: string,
        topHost: string,
        requestHost: string,
        permission: SitePermission,
        port: number,
    ): Promise<string> {
        const promptId = crypto.randomUUID();
        await this.registered.report(
            PermissionRequested({
                promptId,
                pageId,
                question: {
                    permission,
                    origin: { scheme: "https", host: requestHost, port },
                    topLevelOrigin: { scheme: "https", host: topHost, port: 443 },
                },
            }),
        );
        return promptId;
    }

    /**
     * Asks where a download from the page goes, as the engine asks before a file
     * begins: a file that runs code, which the person did not start, so the core
     * asks first whether to go on with it; otherwise a document, whose place the
     * core asks for at once. Answers the download's identity.
     */
    public async downloadAsked(pageId: string, profileId: string, risky: boolean): Promise<string> {
        const filename = risky ? "setup.exe" : "notes.pdf";
        const download = this.download(pageId, profileId, filename, EngineDownloadState.Preparing, null);
        await this.registered.report(
            EngineDownloadDestinationRequested({
                promptId: crypto.randomUUID(),
                download,
                suggestedFilename: filename,
                forcesPrompt: false,
                facts: {
                    suggestedFilename: filename,
                    sanitizedFilename: filename,
                    mimeType: null,
                    extensionRunsCode: risky,
                    mimeTypeRunsCode: false,
                    typesRelated: null,
                },
                userInitiated: !risky,
                sourceHost: "files.example",
            }),
        );
        return download.downloadId;
    }

    /** Reports a download from the page the engine warns about and holds until the person keeps it. */
    public async downloadWarned(pageId: string, profileId: string): Promise<string> {
        const download = this.download(
            pageId,
            profileId,
            "archive.zip",
            EngineDownloadState.AwaitingApproval,
            EngineDownloadWarning.UncommonContent,
        );
        await this.registered.report(EngineDownloadChanged({ download }));
        return download.downloadId;
    }

    /** Reports that the engine stopped a fixture download, as a scene ends one it no longer needs. */
    public async downloadEnded(downloadId: string): Promise<void> {
        const known = this.downloads.get(downloadId);
        if (!known) throw new Error("The fixture reported no such download.");
        await this.registered.report(
            EngineDownloadChanged({
                download: { ...known.report, state: EngineDownloadState.Canceled, warning: null },
            }),
        );
    }

    /**
     * A store listing on the page asked to install `extensionId`, as the engine
     * presents its button's press to the window (`StoreInstallRequested`),
     * through the entry the shell's presentations reach.
     */
    public storeInstall(session: Session, pageId: string, extensionId: string): void {
        ExtensionStore.shared.presented(session, StoreInstallRequested({ pageId, extensionId }));
    }

    /** A store listing on the page asked to remove `extensionId`, presented the same way. */
    public storeRemoval(session: Session, pageId: string, extensionId: string): void {
        ExtensionStore.shared.presented(session, StoreRemovalRequested({ pageId, extensionId }));
    }

    /** Reports that the profile lists one extension, which a removal can ask about. */
    public listExtension(profileId: string, extensionId: string): Promise<void> {
        return this.registered.report(
            ExtensionsListed({
                profileId,
                extensions: [
                    {
                        id: extensionId,
                        name: "Draft Helper",
                        version: "1.2.0",
                        description: "Keeps drafts tidy.",
                        enabled: true,
                        changeable: true,
                        permissions: [],
                        fromWebStore: true,
                        optionsUrl: null,
                        pinned: false,
                        siteAccess: null,
                        unavailableEngines: [],
                    },
                ],
            }),
        );
    }

    /** Reports that the held install's package arrived. */
    public extensionDownloaded(): Promise<void> {
        return this.registered.report(ExtensionDownloaded({ installId: this.held().installId, package: null }));
    }

    /** Reports the engine's question whether to install the held package, and answers its prompt. */
    public async extensionAsks(): Promise<string> {
        const promptId = crypto.randomUUID();
        const install = this.held();
        await this.registered.report(
            ExtensionInstallRequested({
                promptId,
                installId: install.installId,
                question: {
                    extensionId: install.extensionId,
                    name: "Draft Helper",
                    version: "1.2.0",
                    summary: "Keeps drafts tidy.",
                    permissions: ["Read and change your data on alpha.ohm.test"],
                    icon: null,
                    canWithholdSiteAccess: true,
                    withholdsSiteAccess: false,
                },
            }),
        );
        return promptId;
    }

    /** Reports that the held install's package went into its first Space. */
    public extensionInstalled(): Promise<void> {
        const install = this.held();
        return this.registered.report(
            ExtensionInstalled({ installId: install.installId, profileId: install.profileId }),
        );
    }

    /** Reports that the engine could not download the held package. */
    public extensionFailed(): Promise<void> {
        const { installId, profileId } = this.held();
        return this.registered.report(
            ExtensionInstallFailed({ installId, profileId, reason: ExtensionInstallFailure.downloadFailed }),
        );
    }

    /** Begins the same review Settings starts, for the Space its row names. */
    public settingsInstall(session: Session, spaceId: string, extensionId: string): Promise<void> {
        return ExtensionStore.shared.install(session, extensionId, spaceId, []);
    }

    /** Puts a local question over a typed prompt, without committing an intent. */
    public interruptSheet(session: Session): void {
        const { core, windowId } = session;
        const spaceId = core.state.windows.get(windowId)?.shownSpaceId;
        if (!spaceId) throw new Error("The window has no Space.");
        const intent = ShowSpace({ windowId, spaceId });
        WindowQuestions.of(session)?.ask(
            new IntentQuestion(
                session,
                {
                    title: "Local question",
                    message: "",
                    confirmTitle: "OK",
                    isDestructive: false,
                },
                intent,
            ),
        );
    }

    /** Cancels the local question while the page prompt's outro is still running. */
    public resumeSheet(session: Session): void {
        const questions = WindowQuestions.of(session);
        const question = questions?.current;
        if (question instanceof IntentQuestion) questions?.cancel(question);
    }

    /** Deletes a review's temporary Space and returns to the fixture page's Space. */
    public async removeReviewSpace(session: Session, spaceId: string, originalSpaceId: string): Promise<void> {
        const { core, windowId, workspaceId } = session;
        await new SpaceErasure(session).finishAfter(
            BeginDeletingSpace({
                workspaceId,
                windowId,
                spaceId,
                operationId: crypto.randomUUID(),
                newPrimaryId: null,
            }),
        );
        await core.send(ShowSpace({ windowId, spaceId: originalSpaceId }));
    }

    /** Withdraws a permission request the fixture no longer needs. */
    public withdrawPermission(promptId: string): Promise<void> {
        return this.registered.report(PromptWithdrawn({ promptId }));
    }

    private held(): FixtureInstall {
        if (!this.install) throw new Error("The core asked for no extension install.");
        return this.install;
    }

    private download(
        pageId: string,
        profileId: string,
        filename: string,
        state: EngineDownloadState,
        warning: EngineDownloadWarning | null,
    ): EngineDownload {
        const report: EngineDownload = {
            downloadId: crypto.randomUUID(),
            profileId,
            sourcePageId: pageId,
            filename,
            path: null,
            received: 0n,
            total: 4096n,
            startedAt: new Date(Date.UTC(2026, 10, 29)),
            restored: false,
            paused: false,
            state,
            warning,
            interruption: null,
            failureDetail: null,
            approvalToken: warning === null ? "" : "fixture-warning",
            canPause: false,
            canResume: false,
        };
        this.downloads.set(report.downloadId, { report, approvals: 0, cancellations: 0 });
        return report;
    }

    private async script(
        pageId: string,
        sourceUrl: string,
        kind: JavaScriptDialogKind,
        message: string,
        defaultText = "",
    ): Promise<string> {
        const promptId = crypto.randomUUID();
        await this.registered.report(
            ScriptDialogOpened({ promptId, pageId, question: { kind, message, defaultText, sourceUrl } }),
        );
        return promptId;
    }

    // #endregion
}
