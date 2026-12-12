import type { Attachment } from "svelte/attachments";

import {
    EngineKind,
    type ExtensionCopyDestinationList,
    ExtensionCopyDestinations,
    ExtensionCopyLabel,
    type InstalledExtension,
    messageOfRejection,
    type SpaceState,
    TextFormat,
    ToastNotice,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { ExtensionStore } from "../ExtensionStore";
import { ExtensionRegistry } from "./ExtensionRegistry";
import type { ExtensionTabModel } from "./ExtensionTabModel.svelte";

/** The Mac's BrowserExtensionCopySheet and its selection of eligible destinations. */
export class ExtensionCopyModel {
    // #region Variables

    private readonly tab: ExtensionTabModel;
    private readonly text: TextFormat;
    private readonly question: ExtensionCopyDestinations;
    private answer: ExtensionCopyDestinationList | null;
    private selection: ReadonlySet<string>;

    /** The extension whose package will be reviewed again. */
    public readonly item: InstalledExtension;

    /** The reason the core cannot read the destinations, if it refused. */
    public refusal: string | null;

    /** Whether the core has answered after hearing from the target profiles. */
    public get isReady(): boolean {
        return this.answer?.listed ?? false;
    }

    /** The Spaces of the core's answer, in its order, with their current names and ohms. */
    public get destinations(): readonly SpaceState[] {
        const spaces = new Map(this.tab.spaces.map((space) => [space.id, space]));
        return this.answer?.spaceIds.flatMap((id) => spaces.get(id) ?? []) ?? [];
    }

    /** The number of visible destinations selected, as the Mac reports it. */
    public get count(): string {
        return this.text.format(ExtensionCopyLabel.selected.text, [this.selected.length, this.destinations.length]);
    }

    /** The available destinations among the selection, in the order the core offers them. */
    public get selected(): readonly SpaceState[] {
        return this.destinations.filter((space) => this.includes(space.id));
    }

    /** Whether the review can start with the current selection. */
    public get canReview(): boolean {
        return this.isReady && this.selected.length > 0;
    }

    /** Whether the selection includes every available Space. */
    public get allSelected(): boolean {
        return this.destinations.length > 0 && this.selected.length === this.destinations.length;
    }

    // #endregion

    // #region Constructors

    /** Reads eligible Spaces for `item` using the window and source held by `tab`. */
    public constructor(tab: ExtensionTabModel, item: InstalledExtension) {
        this.tab = tab;
        this.item = item;
        this.text = TextFormat.shared;
        this.question = ExtensionCopyDestinations({
            spaceId: tab.space.id,
            engine: EngineKind.chromium,
            extensionId: item.id,
        });
        this.answer = $state.raw(null);
        this.selection = $state.raw(new Set());
        this.refusal = $state(null);
    }

    // #endregion

    // #region Actions - Presentation

    /** Holds focus inside the sheet and restores it when the sheet closes. */
    public show(): Attachment<HTMLDialogElement> {
        return (dialog) => {
            dialog.showModal();
            void this.read();
            return () => dialog.close();
        };
    }

    /** Closes the sheet on Cancel or Escape. */
    public dismiss(dialog?: HTMLDialogElement): void {
        dialog?.close();
        this.tab.stopCopy();
    }

    private async read(): Promise<void> {
        this.refusal = null;
        const core = this.tab.session.core;
        try {
            this.answer = await core.query(this.question);
            if (this.answer.listed) return;
            const registry = ExtensionRegistry.of(this.tab.session);
            await Promise.all(
                this.destinations.map(async (space) => {
                    try {
                        await registry.list(space);
                    } catch (error: unknown) {
                        if (!(error instanceof CoreRejection)) throw error;
                    }
                }),
            );
            this.answer = await core.query(this.question);
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            this.refusal = messageOfRejection(error.rejection) ?? ToastNotice.unavailable.text;
        }
    }

    // #endregion

    // #region Actions - Selection

    /** Whether the Space's copy switch is selected. */
    public includes(spaceId: string): boolean {
        return this.selection.has(spaceId);
    }

    /** Toggles a Space's copy switch. */
    public toggle(spaceId: string): void {
        const next = new Set(this.selection);
        if (next.has(spaceId)) next.delete(spaceId);
        else next.add(spaceId);
        this.selection = next;
    }

    /** Selects all available Spaces, or clears them if all are selected. */
    public toggleAll(): void {
        this.selection = new Set(this.allSelected ? [] : this.destinations.map((space) => space.id));
    }

    /** Opens the existing install review for the eligible selected Spaces. */
    public async review(dialog: HTMLDialogElement): Promise<void> {
        if (!this.canReview) return;
        await this.read();
        if (!dialog.open || !this.canReview || this.refusal) return;
        const [first, ...copies] = this.selected;
        if (!first) return;
        this.dismiss(dialog);
        void ExtensionStore.shared.install(
            this.tab.session,
            this.item.id,
            first.id,
            copies.map((space) => space.id),
        );
    }

    // #endregion
}
