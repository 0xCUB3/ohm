import type { TabState } from "@ohm/contracts";

import type { Session } from "../Session";

// #region Types

/** The titled tab and the page picture the preview can show. */
export interface TabPreviewCardProps {
    readonly session: Session;
    readonly tab: TabState;
    readonly pageId: string | null;
    readonly picture: string | null;
}

// #endregion

/** The tab preview's display address and measured picture, as in BrowserTabPreviewCard. */
export class TabPreviewCardModel {
    // #region Static Variables

    private static readonly placeholderAspect = 0.75;
    private static readonly pictureWidth = 280 - 8 * 2;

    // #endregion

    // #region Variables

    private readonly preview: TabPreviewCardProps;
    private aspect: number;

    /** The core's display domain, if the tab has one. */
    public readonly domain: string | undefined;

    /** The preview picture's height, limited within the card. */
    public readonly height: number;

    // #endregion

    // #region Constructors

    /** Draws the current tab’s picture and remembers its aspect once the image loads. */
    public constructor(preview: TabPreviewCardProps) {
        this.preview = preview;
        this.aspect = $state(TabPreviewCardModel.placeholderAspect);
        this.domain = $derived(this.preview.tab.displayAddress?.domain);
        this.height = $derived(Math.min(TabPreviewCardModel.pictureWidth * this.aspect, 168));
        $effect.pre(() => {
            if (!this.preview.picture) this.aspect = TabPreviewCardModel.placeholderAspect;
        });
    }

    // #endregion

    // #region Actions - Pictures

    /** Reads the aspect of the loaded picture. */
    public loaded(event: Event): void {
        const image = event.currentTarget;
        if (image instanceof HTMLImageElement && image.naturalWidth > 0)
            this.aspect = image.naturalHeight / image.naturalWidth;
    }

    // #endregion
}
