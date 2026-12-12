import { ExtensionChange, ExtensionSettingsLabel, type InstalledExtension, TextFormat } from "@ohm/contracts";

import { ExtensionPages } from "../ExtensionPages";
import { ExtensionStore } from "../ExtensionStore";
import type { ExtensionTabModel } from "./ExtensionTabModel.svelte";

/** The icon, switch and disclosure actions of BrowserExtensionRow. */
export class ExtensionSettingsRow {
    // #region Variables

    private readonly tab: ExtensionTabModel;
    private readonly props: { readonly item: InstalledExtension };
    private readonly text: TextFormat;
    private artwork: string | null;

    /** Whether the disclosure is open. */
    public open: boolean;

    /** The row's live extension record. */
    public get item(): InstalledExtension {
        return this.props.item;
    }

    /** The installed artwork as an address, while this row displays it. */
    public get icon(): string | null {
        return this.artwork;
    }

    /** The accessible name of the enable switch. */
    public get enabledLabel(): string {
        return this.text.format(ExtensionSettingsLabel.enabled.text, [this.item.name]);
    }

    /** Whether the extension's own Settings can be opened. */
    public get showsOptions(): boolean {
        return this.item.enabled && Boolean(this.item.optionsUrl);
    }

    // #endregion

    // #region Constructors

    /** Draws a live extension entry belonging to this tab. */
    public constructor(tab: ExtensionTabModel, props: { readonly item: InstalledExtension }) {
        this.tab = tab;
        this.props = props;
        this.text = TextFormat.shared;
        this.open = $state(false);
        this.artwork = $state.raw(this.address());
        $effect(() => {
            const address = this.address();
            this.artwork = address;
            return () => {
                if (address) URL.revokeObjectURL(address);
            };
        });
        const first = this.artwork;
        $effect(() => () => {
            if (first) URL.revokeObjectURL(first);
        });
    }

    // #endregion

    // #region Actions - Row

    private address(): string | null {
        const bytes = this.tab.icon(this.item.id);
        return bytes ? URL.createObjectURL(new Blob([bytes as BlobPart])) : null;
    }

    /** Opens or closes the detail disclosure. */
    public disclose(): void {
        this.open = !this.open;
    }

    /** Sets whether the extension runs. */
    public setEnabled(enabled: boolean): void {
        void ExtensionStore.shared.change(
            this.tab.session,
            this.tab.space.id,
            this.item.id,
            enabled ? ExtensionChange.Enable : ExtensionChange.Disable,
        );
    }

    /** Opens the extension's page in the engine manager. */
    public manage(): void {
        this.tab.open(ExtensionPages.shared.details(this.item.id));
    }

    /** Opens its options, when offered. */
    public options(): void {
        if (this.item.optionsUrl) this.tab.open(this.item.optionsUrl);
    }

    /** Opens the copy sheet for this extension. */
    public copy(): void {
        this.tab.copy(this.item);
    }

    /** Asks whether to remove this extension. */
    public remove(): void {
        this.tab.remove(this.item.id);
    }

    // #endregion
}
