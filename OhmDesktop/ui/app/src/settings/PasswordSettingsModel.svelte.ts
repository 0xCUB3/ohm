import { PasswordConcern, SetCredentialPreferences, SettingsLabel } from "@ohm/contracts";
import { ShellPasswordAction, type ShellPasswordList, type ShellSavedLogin } from "@ohm/core-client";

import type { Session } from "../Session";
import { SpaceAccess } from "../spaces/SpaceAccess";
import { WindowNotices } from "../WindowNotices";
import { PasswordFilesModel } from "./PasswordFilesModel.svelte";
import { PasswordSort } from "./PasswordSort";

// #region Types

interface PasswordSettingsSource {
    readonly space: string;
}

// #endregion

/** The redacted list of BrowserPasswordSettingsPane. Settings never gets an opened record. */
export class PasswordSettingsModel {
    // #region Variables

    private readonly session: Session;
    private readonly source: PasswordSettingsSource;
    private readonly access = SpaceAccess.shared;
    private pickedSpace = $state<string | null>(null);
    private revision = $state(0);
    private selectedIds = $state.raw<ReadonlySet<string>>(new Set());
    public readonly space = $derived.by(() => this.pickedSpace ?? this.source.space);
    public list = $state.raw<ShellPasswordList | null>(null);
    private managing = $state(false);
    public readonly files: PasswordFilesModel;
    public readonly busy = $derived.by(() => this.managing || this.files.busy);
    public readonly spaceName = $derived.by(() => this.currentSpace?.settings.name ?? "");
    public readonly ownedCount = $derived(this.list?.ownedCount ?? 0);
    public failed = $state(false);
    public search = $state("");
    public sort = $state(PasswordSort.name.id);
    public concern = $state("");
    public readonly sorts = PasswordSort.all;
    public readonly concerns = PasswordConcern.all;
    public readonly actions = ShellPasswordAction;

    public readonly destinations = $derived(
        this.list?.spaces.filter((space) => space.id !== this.space && !space.isLocked) ?? [],
    );
    private readonly accessLocked = $derived.by(() => {
        this.session.coreVersion;
        const space = this.currentSpace;
        return space ? this.access.isLocked(this.session.core, space) : false;
    });
    public readonly locked = $derived(
        this.accessLocked || (this.list?.spaces.some((space) => space.id === this.space && space.isLocked) ?? false),
    );
    public readonly available = $derived(this.list?.space === this.space && this.list.available && !this.locked);
    public readonly records = $derived(this.available ? (this.list?.records ?? []) : []);
    public readonly selected = $derived(this.records.filter((record) => this.selectedIds.has(record.id)));
    public readonly canExportSelection = $derived(this.selected.some((record) => record.owner === this.space));
    public readonly single = $derived(this.selected.length === 1);
    public readonly canShowNotes = $derived(this.single && this.selected[0]?.hasNotes === true);
    public readonly canShowCode = $derived(this.single && this.selected[0]?.hasCode === true);
    public readonly unlockLabel = SettingsLabel.unlockSpace.text;
    public readonly unlockFailure = $derived.by(() => this.access.useAccessFailure(this.session, this.space));
    public readonly verifying = $derived.by(() => this.access.useIsVerifying(this.session, this.space));

    private readonly currentSpace = $derived.by(() =>
        this.session.core.state.space(this.session.workspaceId, this.space),
    );
    public readonly isEnabled = $derived(this.currentSpace?.settings.credentialPreferences.isEnabled ?? false);

    // #endregion

    // #region Constructors

    public constructor(session: Session, source: PasswordSettingsSource) {
        this.session = session;
        this.source = source;
        this.files = new PasswordFilesModel(session, this, () => this.refresh());
        $effect(() => this.load());
    }

    // #endregion

    // #region Actions - Inventory

    private refresh(): void {
        this.revision += 1;
    }

    private load(): () => void {
        const { session, space, search, sort, concern, revision, currentSpace } = this;
        session.coreVersion;
        const shell = session.shell;
        const filter = { search, sort: PasswordSort.named(sort).id, concern };
        let current = true;
        this.failed = false;
        if (!shell || !currentSpace) {
            this.list = null;
            return () => undefined;
        }
        const timer = window.setTimeout(
            () => {
                void shell.listPasswords(space, filter).then(
                    (answer) => {
                        if (current && revision === this.revision) this.list = answer;
                    },
                    () => {
                        if (!current) return;
                        this.list = null;
                        this.failed = true;
                    },
                );
            },
            search ? 160 : 0,
        );
        return () => {
            current = false;
            window.clearTimeout(timer);
        };
    }

    public changeSpace(space: string): void {
        this.list = null;
        this.pickedSpace = space;
        this.selectedIds = new Set();
    }

    public selects(record: ShellSavedLogin): boolean {
        return this.selectedIds.has(record.id);
    }

    public pick(record: ShellSavedLogin): void {
        const ids = new Set(this.selectedIds);
        if (ids.has(record.id)) ids.delete(record.id);
        else ids.add(record.id);
        this.selectedIds = ids;
    }

    public selectAll(): void {
        this.selectedIds = new Set(this.records.map((record) => record.id));
    }

    public concernTitle(name: string): string {
        return PasswordConcern.named(name)?.title ?? "";
    }

    public concernMessage(name: string): string {
        return PasswordConcern.named(name)?.message ?? "";
    }

    public ownerName(record: ShellSavedLogin): string | undefined {
        const group = this.list?.group;
        return group && group.length > 1 ? group.find((space) => space.id === record.owner)?.name : undefined;
    }

    // #endregion

    // #region Actions - Changes

    public unlock(): void {
        if (!this.currentSpace || this.verifying) return;
        void this.access.unlockSpace(this.session, this.currentSpace);
    }

    public setEnabled(enabled: boolean): void {
        const space = this.currentSpace;
        if (!space || this.locked) return;
        void this.session.core.send(
            SetCredentialPreferences({
                workspaceId: this.session.workspaceId,
                spaceId: space.id,
                preferences: { ...space.settings.credentialPreferences, isEnabled: enabled },
            }),
        );
    }

    public perform(action: ShellPasswordAction, destination?: string): void {
        const empty = action === ShellPasswordAction.add || action === ShellPasswordAction.removeUnreadable;
        const records = empty ? [] : this.selected;
        if (this.busy || !this.available || (!empty && records.length === 0)) return;
        const shell = this.session.shell;
        if (!shell) return;
        this.managing = true;
        void shell
            .managePasswords(action, {
                space: this.space,
                records: records.map(({ id, owner, revision }) => ({ id, owner, revision })),
                destination,
            })
            .then(
                (changed) => {
                    if (changed && action === ShellPasswordAction.copy)
                        WindowNotices.shared.post({ message: "Password copied", symbol: "doc.on.clipboard" });
                    if (changed) this.selectedIds = new Set();
                },
                () => {
                    WindowNotices.shared.postFailure("Ohm couldn’t complete the password action.");
                },
            )
            .finally(() => {
                this.managing = false;
                this.refresh();
            });
    }

    // #endregion
}
