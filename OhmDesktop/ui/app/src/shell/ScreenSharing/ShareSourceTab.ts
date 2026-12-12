import type { ShareableTab } from "@ohm/contracts";

/** A tab named and drawn as BrowserShareSourceTabRow draws it on the Mac. */
export class ShareSourceTab {
    // #region Variables

    public readonly pageId: string;
    public readonly title: string;
    public readonly detail: string | null;
    public readonly icon: Uint8Array | null;

    // #endregion

    // #region Constructors

    public constructor(tab: ShareableTab, isRequestingTab: boolean, sidebarTitle?: string) {
        const host = ShareSourceTab.host(tab.url);
        this.pageId = tab.pageId;
        this.title = sidebarTitle || tab.title || host || tab.url || "";
        this.detail = isRequestingTab ? "This Tab" : host && host !== this.title ? host : null;
        this.icon = tab.icon;
    }

    // #endregion

    // #region Actions - Presentation

    /** Gives the image its favicon for the lifetime of the row. */
    public drawIcon(image: HTMLImageElement): () => void {
        if (!this.icon) return () => undefined;
        const url = URL.createObjectURL(new Blob([this.icon as Uint8Array<ArrayBuffer>], { type: "image/png" }));
        image.src = url;
        return () => URL.revokeObjectURL(url);
    }

    private static host(address: string | null): string | null {
        if (!address) return null;
        return URL.parse(address)?.host || null;
    }

    // #endregion
}
