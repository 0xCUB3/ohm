import { untrack } from "svelte";

import { ShareSourceChoice, type ShareSourcesOffered, SitePermission, TabPlacement } from "@ohm/contracts";

import type { Session } from "../../Session";
import { SpaceAccess } from "../../spaces/SpaceAccess";
import { SheetModel } from "../prompts/PromptSheet/SheetModel.svelte";
import { ShareSourceTab } from "./ShareSourceTab";
import type { WindowShareSources } from "./WindowShareSources.svelte";

/** BrowserShareSourcePicker's focus, tab selection and audio choice. */
export class ShareSourcePickerModel {
    // #region Static Variables

    public static readonly permission = SitePermission.screenSharing;
    public static readonly label = "Choose what to share";
    public static readonly tabsLabel = "Tabs";
    public static readonly cancelLabel = "Don't Share";
    public static readonly audioLabel = "Also share tab audio";
    public static readonly windowsLabel = "Window or Screen…";
    public static readonly confirmLabel = "Share Tab";

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly sources: WindowShareSources;
    private readonly offer: ShareSourcesOffered;
    private readonly shownPageId: () => string | null;
    public readonly sheet: SheetModel;
    public readonly asksAudio: boolean;
    public sharesAudio = $state(true);
    private selection = $state<string | null>(null);

    private readonly requesting = $derived.by(() => this.session.state.pages.get(this.offer.pageId));
    private readonly space = $derived.by(
        () => this.requesting && this.session.state.space(this.requesting.workspaceId, this.requesting.spaceId),
    );
    private readonly overRequester = $derived.by(() => this.shownPageId() === this.offer.pageId);
    public readonly tabs = $derived(this.listedTabs());
    private readonly chosen = $derived(this.tabs.find((tab) => tab.pageId === this.selection) ?? null);
    public readonly canShareTab = $derived(this.chosen !== null);

    public readonly title = $derived.by(() =>
        this.overRequester
            ? this.tabs.find((tab) => tab.pageId === this.offer.pageId)?.title ||
              this.requesting?.live.title ||
              this.offer.site
            : this.offer.site,
    );

    // #endregion

    // #region Constructors

    public constructor(
        session: Session,
        sources: WindowShareSources,
        offer: ShareSourcesOffered,
        shownPageId: () => string | null,
    ) {
        this.session = session;
        this.sources = sources;
        this.offer = offer;
        this.shownPageId = shownPageId;
        this.asksAudio = offer.audio;
        this.sheet = new SheetModel({
            onPrimary: () => this.shareTab(),
            onSecondary: () => this.shareWindowOrScreen(),
            onEscape: () => this.cancel(),
        });
        $effect(() => {
            const space = this.space;
            if (space && SpaceAccess.shared.isLocked(this.session.core, space)) untrack(() => this.cancel());
        });
    }

    // #endregion

    // #region Actions - Tabs

    private listedTabs(): readonly ShareSourceTab[] {
        const asking = this.requesting;
        const tabs = this.space?.tabs ?? [];
        const sidebar = [
            ...tabs.filter((tab) => tab.placement === TabPlacement.pinned),
            ...tabs.filter((tab) => tab.placement !== TabPlacement.pinned),
        ];
        const sorted = new Map<string, ShareSourceTab>();
        const transient: ShareSourceTab[] = [];
        for (const tab of this.offer.tabs) {
            const page = this.session.state.pages.get(tab.pageId);
            if (!page?.phase.holdsEnginePage || !asking || page.workspaceId !== asking.workspaceId) continue;
            const state = sidebar.find((candidate) => candidate.id === page.tabId);
            const row = new ShareSourceTab(tab, this.overRequester && tab.pageId === asking.id, state?.displayTitle);
            if (state) sorted.set(state.id, row);
            if (page.tabId === null && page.spaceId === asking.spaceId) transient.push(row);
        }
        return [...sidebar.flatMap((tab) => sorted.get(tab.id) ?? []), ...transient];
    }

    /** Marks a tab as the candidate without granting access until Share Tab. */
    public select(tab: ShareSourceTab): void {
        this.selection = tab.pageId;
    }

    public isSelected(tab: ShareSourceTab): boolean {
        return this.selection === tab.pageId;
    }

    // #endregion

    // #region Actions - Answering

    public cancel(): void {
        this.sources.answer(this.offer, ShareSourceChoice.Cancel);
    }

    public shareTab(): void {
        if (this.chosen) {
            this.sources.answer(
                this.offer,
                ShareSourceChoice.Tab,
                this.chosen.pageId,
                this.asksAudio && this.sharesAudio,
            );
        }
    }

    public shareWindowOrScreen(): void {
        this.sources.answer(this.offer, ShareSourceChoice.WindowOrScreen);
    }

    // #endregion
}
