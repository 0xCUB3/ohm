import { SidebarLayout } from "./SidebarLayout";

// #region Types

/**
 * A window's sidebar layout on this device, as the Mac's `BrowserWindowState`:
 * how wide the sidebar is and whether it is shown.
 */
interface WindowLayout {
    readonly id: string;
    readonly sidebarWidth?: number;
    readonly sidebarIsPresented?: boolean;
}

/** A change to a window's persisted sidebar width or presentation. */
export interface SidebarLayoutChange {
    readonly width?: number;
    readonly isPresented?: boolean;
}

// #endregion

/**
 * Persists each window's sidebar width and visibility in browser storage,
 * keeping the most recently used windows as the Mac's `BrowserWindowLayouts` does.
 */
export class SidebarLayoutStore {
    // #region Static Variables

    /** Every window's layout, the window used longest ago first. */
    private static readonly layoutsKey = "ohm.windowLayouts.v1";

    /** The width a window last committed, which a window keeping none of its own opens with. */
    private static readonly widthKey = "ohm.sidebarWidth";

    /** More windows than anyone keeps open; the one used longest ago is forgotten first. */
    private static readonly maximumCount = 16;

    /** Shared device-local sidebar layout store. */
    public static readonly shared = new SidebarLayoutStore();

    // #endregion

    // #region Actions - Persistence

    /** The width the window `id` opens its sidebar at: its own, or the one last committed. */
    public initialWidth(id: string): number {
        const own = this.readLayouts().find((layout) => layout.id === id)?.sidebarWidth;
        if (typeof own === "number" && Number.isFinite(own) && own > 0) return SidebarLayout.clampWidth(own);
        try {
            const last = Number(localStorage.getItem(SidebarLayoutStore.widthKey));
            return last > 0 ? SidebarLayout.clampWidth(last) : SidebarLayout.widths.ideal;
        } catch {
            return SidebarLayout.widths.ideal;
        }
    }

    /** Whether the window `id` opens with its sidebar shown, as it last had it. */
    public initialIsPresented(id: string): boolean {
        return this.readLayouts().find((layout) => layout.id === id)?.sidebarIsPresented ?? true;
    }

    /**
     * Keeps what changed of the window's sidebar as its most recently used
     * layout. A committed width also becomes the width new windows open with.
     */
    public capture(id: string, change: SidebarLayoutChange): void {
        const layouts = this.readLayouts();
        const previous = layouts.find((layout) => layout.id === id) ?? { id };
        const width =
            change.width !== undefined && Number.isFinite(change.width) && change.width > 0 ? change.width : undefined;
        const next: WindowLayout = {
            ...previous,
            ...(width !== undefined ? { sidebarWidth: width } : {}),
            ...(change.isPresented !== undefined ? { sidebarIsPresented: change.isPresented } : {}),
        };
        if (width !== undefined) this.write(SidebarLayoutStore.widthKey, String(width));
        if (next.sidebarWidth === previous.sidebarWidth && next.sidebarIsPresented === previous.sidebarIsPresented) {
            return;
        }
        const kept = [...layouts.filter((layout) => layout.id !== id), next].slice(-SidebarLayoutStore.maximumCount);
        this.write(SidebarLayoutStore.layoutsKey, JSON.stringify(kept));
    }

    private readLayouts(): WindowLayout[] {
        try {
            const parsed: unknown = JSON.parse(localStorage.getItem(SidebarLayoutStore.layoutsKey) ?? "[]");
            return Array.isArray(parsed)
                ? parsed.filter((layout): layout is WindowLayout => typeof layout?.id === "string")
                : [];
        } catch {
            return [];
        }
    }

    private write(key: string, value: string): void {
        try {
            localStorage.setItem(key, value);
        } catch {
            // Storage can be missing or refuse a write; the sidebar falls back to its ideal width.
        }
    }

    // #endregion
}
