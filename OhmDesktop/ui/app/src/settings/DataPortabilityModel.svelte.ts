import {
    type ExportFormat,
    ExportWorkspace,
    ImportSpaces,
    messageOfRejection,
    PortabilityAction,
    PromptLabel,
    ProtectedSpaceExportUnavailable,
    ReadArchive,
    SettingsLabel,
    SetupLabel,
    type SpaceState,
    TextFormat,
    TextJoinStyle,
    WorkspaceAllowsProtectedExport,
} from "@ohm/contracts";
import { CoreRejection, type ShellTransport } from "@ohm/core-client";

import { CoreAnswer } from "../core/CoreAnswer.svelte";
import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";
import { WindowNotices } from "../WindowNotices";

// #region Types

interface PortabilityStatus {
    readonly text: string;
    readonly symbol: string;
    readonly failed: boolean;
}

// #endregion

/** Runs the file actions of the Mac's BrowserDataPortabilityModel through the core and the system dialogs. */
export class DataPortabilityModel {
    // #region Variables

    private readonly session: Session;
    private readonly exportAnswer: CoreAnswer<WorkspaceAllowsProtectedExport>;
    private readonly access = SpaceAccess.shared;
    private pending = $state(false);
    private progress = $state("");

    public readonly actions = PortabilityAction.all;
    public readonly unlockInstructions = SettingsLabel.unlockSpacesToExport.text;
    public readonly unlockTitle = SettingsLabel.unlockSpace.text;
    public readonly cancelTitle = PromptLabel.cancel.text;
    public readonly progressMessage = $derived(this.progress);
    public status = $state<PortabilityStatus | null>(null);

    private readonly protectedSpaces = $derived.by(() => {
        const workspace = this.session.state.workspaces.get(this.session.workspaceId);
        const spaces = workspace ? workspace.order.flatMap((id) => workspace.spaces.get(id) ?? []) : [];
        return spaces.filter((space) => space.settings.requiresAuthentication);
    });

    public readonly exportUnavailable = $derived.by(() =>
        this.exportAnswer.current === false ? messageOfRejection(ProtectedSpaceExportUnavailable()) : null,
    );

    public readonly lockedSpaces = $derived.by(() => {
        if (this.exportAnswer.current !== true) return [];
        this.session.coreVersion;
        return this.protectedSpaces.filter((space) => this.access.isLocked(this.session.core, space));
    });

    /** Keep room for the instructions and up to three Space rows across lock changes. */
    public readonly reservedRows = $derived.by(() =>
        this.exportAnswer.current === true ? Math.min(this.protectedSpaces.length, 3) + 1 : 1,
    );

    public readonly isVerifying = $derived.by(() => this.access.useIsVerifying(this.session));
    public readonly unlockInProgress = $derived.by(
        () => (this.session.coreVersion, this.isVerifying || this.access.isAuthenticating(this.session.core)),
    );

    public get isBusy(): boolean {
        return this.pending || this.unlockInProgress || this.session.shell === null;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        this.exportAnswer = new CoreAnswer(session, () =>
            WorkspaceAllowsProtectedExport({ workspaceId: session.workspaceId }),
        );
    }

    // #endregion

    // #region Actions - Space access

    public hides(action: PortabilityAction): boolean {
        return action.exportFormat !== null && (this.exportAnswer.current !== true || this.lockedSpaces.length > 0);
    }

    public unlockLabel(space: SpaceState): string {
        return TextFormat.shared.format(SettingsLabel.unlockSpaceNamed.text, [space.settings.name]);
    }

    public async unlock(space: SpaceState): Promise<void> {
        this.status = null;
        if (await this.access.unlockSpace(this.session, space)) return;
        const failure = this.access.useAccessFailure(this.session, space.id);
        if (failure) this.status = { text: failure, symbol: "exclamationmark.triangle.fill", failed: true };
    }

    public cancelUnlock(): void {
        this.access.cancelVerification(this.session);
    }

    // #endregion

    // #region Actions - Files

    /** Offers the system file panel and reports the result in the section's status row. */
    public async run(action: PortabilityAction): Promise<void> {
        const shell = this.session.shell;
        if (!shell || this.isBusy || this.hides(action)) return;
        this.pending = true;
        try {
            const format = action.exportFormat;
            if (!format) {
                await this.open(shell, action);
                return;
            }
            const message = await this.save(shell, action, format);
            if (message) this.status = { text: message, symbol: "checkmark.circle", failed: false };
        } catch (error) {
            this.status = {
                text: DataPortabilityModel.failureText(error, action),
                symbol: "exclamationmark.triangle.fill",
                failed: true,
            };
        } finally {
            this.progress = "";
            this.pending = false;
        }
    }

    private async save(shell: ShellTransport, action: PortabilityAction, format: ExportFormat): Promise<string | null> {
        const { core, workspaceId } = this.session;
        this.status = null;
        this.progress = action.progressMessage;
        const document = await core.query(ExportWorkspace({ workspaceId, format }));
        this.progress = "";
        const saved = await shell.saveFile(
            format.fileName,
            action.fileDescription,
            action.fileExtension,
            document.contents,
        );
        if (!saved.saved && saved.path !== null) throw new Error(action.failureMessage);
        return saved.saved ? format.savedMessage : null;
    }

    private async open(shell: ShellTransport, action: PortabilityAction): Promise<void> {
        const path = await shell.openFile(action.title, [
            { description: action.fileDescription, extensions: [action.fileExtension] },
        ]);
        if (!path) return;
        this.status = null;
        this.progress = action.progressMessage;
        const { core, workspaceId, windowId } = this.session;
        const { spaces } = await core.query(ReadArchive({ path }));
        await core.send(ImportSpaces({ workspaceId, windowId, spaces }));
        const tabs = spaces.reduce((count, space) => count + space.tabs.length, 0);
        const history = spaces.reduce((count, space) => count + space.history.length, 0);
        const format = TextFormat.shared;
        const counts = format.join(TextJoinStyle.conjunction, [
            format.plural({ one: SetupLabel.importOneSpace.text, other: SetupLabel.importSpaces.text }, spaces.length, [
                spaces.length,
            ]),
            format.plural({ one: SetupLabel.importOneTab.text, other: SetupLabel.importTabs.text }, tabs, [tabs]),
            format.plural(
                { one: SettingsLabel.importedOneHistoryEntry.text, other: SettingsLabel.importedHistoryEntries.text },
                history,
                [history],
            ),
        ]);
        const message = format.format(SettingsLabel.importedBrowserData.text, [counts]);
        // Import switches to the first new Space, so the notice follows the window out of Settings.
        WindowNotices.shared.post({ message, symbol: "checkmark.circle" });
    }

    private static failureText(error: unknown, action: PortabilityAction): string {
        const reason = error instanceof CoreRejection ? messageOfRejection(error.rejection) : null;
        return reason ?? action.failureMessage;
    }

    // #endregion
}
