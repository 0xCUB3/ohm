import { SidebarRowKind } from "@ohm/contracts";

/** The identity of a selectable tab or folder, as in the Mac's BrowserSelectionItemID. */
export class SidebarItem {
    // #region Actions - Identity

    /** Identifies a tab, including a member of a split. */
    public static tab(id: string): string {
        return SidebarItem.key(SidebarRowKind.tab, id);
    }

    /** Identifies a folder independently of tab identities. */
    public static folder(id: string): string {
        return SidebarItem.key(SidebarRowKind.folder, id);
    }

    /** Reads the kind and the core's identifier from a selection key. */
    public static parts(key: string): { id: string; kind: SidebarRowKind } {
        const separator = key.indexOf(":");
        return { id: key.slice(separator + 1), kind: SidebarRowKind.all[Number(key.slice(0, separator))] };
    }

    private static key(kind: SidebarRowKind, id: string): string {
        return `${kind.tag}:${id}`;
    }

    // #endregion
}
