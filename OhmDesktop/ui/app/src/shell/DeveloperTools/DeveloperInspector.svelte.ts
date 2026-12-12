import { LayoutInspector, type PageArea } from "@ohm/contracts";

import type { DeveloperPageModel } from "./DeveloperPageModel.svelte";

/** Hosts the inspector's engine-owned frontend in the card of the page it inspects. */
export class DeveloperInspector {
    // #region Static Variables

    public static readonly label = "Web Inspector";

    // #endregion

    // #region Variables

    private readonly model: DeveloperPageModel;
    private surface = $state("");
    private area = $state.raw<PageArea | null>(null);

    public readonly contentId = $derived.by(() => (this.model.showsInspector ? this.surface : ""));

    public readonly pageStyle = $derived.by(() => {
        const area = this.contentId ? this.area : null;
        return area ? `left:${area.x}px;top:${area.y}px;width:${area.width}px;height:${area.height}px` : undefined;
    });

    // #endregion

    // #region Constructors

    public constructor(model: DeveloperPageModel) {
        this.model = model;
        $effect(() => this.resolveSurface());
        $effect(() => this.layoutPage());
    }

    // #endregion

    // #region Actions - Presentation

    private resolveSurface(): (() => void) | undefined {
        if (!this.model.showsInspector) return;
        this.model.state.inspectorRevision;
        const shell = this.model.session.shell;
        if (!shell) return;

        const pending = new AbortController();
        void shell.inspectorSurface(this.model.pageId, pending.signal).then(
            (contentId) => {
                if (!pending.signal.aborted) this.surface = contentId;
            },
            () => undefined,
        );
        return () => pending.abort();
    }

    private layoutPage(): (() => void) | undefined {
        const { pageId, session, surfaceSize } = this.model;
        const { width, height } = surfaceSize;
        if (!this.contentId || !width || !height) {
            this.area = null;
            return;
        }

        this.model.state.inspectorRevision;
        const pending = new AbortController();
        void session.core.request(LayoutInspector({ pageId, width, height }), pending.signal).then(
            (layout) => {
                if (!pending.signal.aborted) this.area = layout.page;
            },
            () => undefined,
        );
        return () => pending.abort();
    }

    // #endregion
}
