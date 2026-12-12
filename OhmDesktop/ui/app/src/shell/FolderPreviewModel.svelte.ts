import { onMount } from "svelte";

import { TabPreviewLabel, type TabState, UtilityLabel } from "@ohm/contracts";
import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import { SpecialKey } from "../core/SpecialKey";
import type { TabPreviewLayerModel } from "./TabPreviewLayerModel.svelte";

/** The search and focus of a folder card, as in BrowserFolderPreviewCard on the Mac. */
export class FolderPreviewModel {
    // #region Variables

    private readonly layer: TabPreviewLayerModel;

    /** The field that takes keyboard focus when the card has opened. */
    public search: HTMLInputElement | undefined;

    /** The filter text that holds the card open while it is entered. */
    public query: string;

    /** The tabs that match the query in the folder's sidebar order. */
    public readonly matches: readonly TabState[];

    /** What the card shows when its list is empty. */
    public readonly emptyMessage: string;

    // #endregion

    // #region Constructors

    /** Filters the current folder's rows and passes a picked result back to its layer. */
    public constructor(layer: TabPreviewLayerModel) {
        this.layer = layer;
        this.search = $state<HTMLInputElement>();
        this.query = $state("");
        this.matches = $derived.by(() => this.filter());
        this.emptyMessage = $derived(
            this.layer.folderTabs.length ? UtilityLabel.noResults.text : TabPreviewLabel.noTabs.text,
        );
        $effect(() => {
            if (!this.query.length) return;
            this.layer.outer.held = true;
            return () => this.layer.outer.release();
        });
        onMount(() => {
            const timer = setTimeout(
                () => this.focus(),
                Timed.reducesMotion() ? 0 : Timed.of(motion.tabPreview).duration,
            );
            return () => clearTimeout(timer);
        });
    }

    // #endregion

    // #region Actions - Searching

    /** Gives the search field the keyboard unless it would steal recent typing. */
    public focus(): void {
        if (this.search && !this.layer.recentlyTyped) this.search.focus({ preventScroll: true });
    }

    /** Shows the first matching tab when Return submits the search. */
    public openFirst(event: KeyboardEvent): void {
        const first = this.matches[0];
        if (!SpecialKey.returnKey.matches(event) || event.isComposing || !first) return;
        event.preventDefault();
        this.layer.select(first.id);
    }

    private filter(): readonly TabState[] {
        const needle = this.fold(this.query.trim());
        const tabs = this.layer.folderTabs;
        return needle
            ? tabs.filter(
                  (tab) =>
                      this.fold(tab.displayTitle).includes(needle) ||
                      (tab.displayAddress && this.fold(tab.displayAddress.domain).includes(needle)),
              )
            : tabs;
    }

    private fold(text: string): string {
        return text
            .normalize("NFD")
            .replace(/\p{Mark}/gu, "")
            .toLocaleLowerCase();
    }

    // #endregion
}
