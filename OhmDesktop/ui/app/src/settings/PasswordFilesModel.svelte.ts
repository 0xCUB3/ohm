import { untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import type { ShellPasswordImportAccount, ShellPasswordSelection } from "@ohm/core-client";

import type { Session } from "../Session";
import { WindowNotices } from "../WindowNotices";
import { PasswordImportModel } from "./PasswordImportModel.svelte";
import type { PasswordSettingsModel } from "./PasswordSettingsModel.svelte";

// #region Types

// A snapshot of the Space and selected revisions under the plaintext warning.
interface PasswordExport {
    readonly selection: ShellPasswordSelection;
    readonly name: string;
}

// #endregion

/** The file actions of BrowserPasswordSettingsPane, using the host's native file and verification flow. */
export class PasswordFilesModel {
    // #region Variables

    private request: AbortController | null = null;
    private exporting = false;
    public review = $state.raw<PasswordImportModel | null>(null);
    public warning = $state.raw<PasswordExport | null>(null);
    public busy = $state(false);
    public importing = $state(false);
    public readonly supported = $derived.by(() => this.session.shell?.supportsPasswordFiles === true);

    // #endregion

    // #region Constructors

    public constructor(
        private readonly session: Session,
        private readonly settings: PasswordSettingsModel,
        private readonly refresh: () => void,
    ) {
        $effect(() => {
            this.settings.space;
            this.settings.locked;
            return () => untrack(() => this.stop());
        });
    }

    // #endregion

    // #region Actions - Presentation

    public modal(): Attachment<HTMLDialogElement> {
        return (dialog) => {
            dialog.showModal();
            return () => dialog.close();
        };
    }

    public cancelExport(): void {
        this.warning = null;
    }

    public warnBeforeExport(onlySelection: boolean): void {
        if (this.busy || !this.settings.available) return;
        const space = this.settings.space;
        const records = onlySelection ? this.settings.selected.filter((record) => record.owner === space) : [];
        if (onlySelection ? records.length === 0 : this.settings.ownedCount === 0) return;
        this.warning = {
            name: this.settings.spaceName,
            selection: { space, records: records.map(({ id, owner, revision }) => ({ id, owner, revision })) },
        };
    }

    public cancelReview(event: Event): void {
        event.preventDefault();
        if (!this.busy) this.stop();
    }

    public stop(): void {
        if (this.request || this.review) void this.session.shell?.cancelPasswordImport().catch(() => undefined);
        if (!this.exporting) {
            this.request?.abort();
            this.request = null;
            this.busy = false;
            this.importing = false;
        }
        this.review = null;
        this.warning = null;
    }

    // #endregion

    // #region Actions - Files

    public async export(): Promise<void> {
        const warning = this.warning;
        this.warning = null;
        const shell = this.session.shell;
        if (!warning || !shell || this.busy || warning.selection.space !== this.settings.space) return;
        const request = this.begin();
        this.exporting = true;
        try {
            if (await shell.exportPasswords(warning.selection)) {
                WindowNotices.shared.post({ message: "Passwords exported", symbol: "checkmark.circle.fill" });
            }
        } catch {
            this.report(request, "Ohm couldn’t export those passwords.");
        } finally {
            this.exporting = false;
            this.finish(request);
        }
    }

    public async import(): Promise<void> {
        const shell = this.session.shell;
        if (!shell || !this.settings.isEnabled || this.busy || !this.settings.available) return;
        const request = this.begin();
        try {
            const preview = await shell.importPasswords(this.settings.space, request.signal);
            if (!preview || request.signal.aborted) return;
            if (preview.error) WindowNotices.shared.postFailure(preview.error);
            if (preview.id) this.review = new PasswordImportModel(preview.id, preview);
        } catch {
            this.report(request, "Ohm couldn’t read that password file.");
        } finally {
            this.finish(request);
        }
    }

    public async compare(account: ShellPasswordImportAccount): Promise<void> {
        const shell = this.session.shell;
        const review = this.review;
        const row = account.candidates[0]?.row;
        if (!shell || !review || row === undefined || this.busy) return;
        const request = this.begin();
        try {
            await shell.comparePasswordImport(review.id, row, request.signal);
        } catch {
            this.report(request, "Ohm couldn’t show these passwords.");
        } finally {
            this.finish(request);
        }
    }

    public async commit(): Promise<void> {
        const shell = this.session.shell;
        const review = this.review;
        if (!shell || !review || this.busy) return;
        const request = this.begin();
        this.importing = true;
        try {
            const result = await shell.commitPasswordImport(review.id, review.rows, request.signal);
            if (!result || request.signal.aborted) return;
            this.review = null;
            if (result.error) {
                WindowNotices.shared.postFailure(result.error);
                return;
            }
            this.refresh();
            WindowNotices.shared.post({
                message:
                    "Password import finished: " +
                    result.imported +
                    " imported, " +
                    result.skipped +
                    " skipped, " +
                    result.rejected +
                    " rejected",
                symbol: "checkmark.circle.fill",
            });
        } catch {
            this.report(request, "Ohm couldn’t import these passwords.");
            if (!request.signal.aborted) this.stop();
        } finally {
            this.finish(request);
        }
    }

    private begin(): AbortController {
        const request = new AbortController();
        this.request = request;
        this.busy = true;
        return request;
    }

    private finish(request: AbortController): void {
        if (this.request !== request) return;
        this.request = null;
        this.busy = false;
        this.importing = false;
    }

    private report(request: AbortController, message: string): void {
        if (!request.signal.aborted) WindowNotices.shared.postFailure(message);
    }

    // #endregion
}
