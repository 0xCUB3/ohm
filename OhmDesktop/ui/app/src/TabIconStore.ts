// #region Types

/** One tab's kept image, with the icon address its page drew it for. */
interface StoredIcon {
    readonly tabId: string;
    readonly address: string;
    readonly image: Uint8Array;
    readonly updated: number;
}

// #endregion

/**
 * The images tabs wore, kept across launches, as the host's image store the
 * core leaves to its platforms (`SessionAdopted` names images "for the host's
 * image store; the core keeps none of them"). The Mac keeps them in its
 * FaviconAssets; here the interface keeps the last image each tab's page drew,
 * with the icon address it drew it for, so a tab whose page isn't loaded
 * after a relaunch still shows its site's icon, or, before its own page has
 * drawn one, the image another tab kept for the same address. A tab whose
 * address has moved on shows nothing stored until its page draws again.
 * Each window is its own document, so the document keeps one.
 */
export class TabIconStore {
    // #region Static Variables

    /** The document's store. */
    public static readonly shared = new TabIconStore();

    private static readonly databaseName = "ohm-tab-icons";
    private static readonly storeName = "icons";

    /** More tabs than anyone keeps; the images used longest ago go first. */
    private static readonly maximumCount = 1000;
    private static readonly keptCount = 800;

    /** The images kept between prunes while a window runs, so a long session can't pass the limit by much. */
    private static readonly writesBetweenPrunes = 100;

    // #endregion

    // #region Variables

    private opened: Promise<IDBDatabase | null> | null;
    private writesSincePrune: number;

    // #endregion

    // #region Constructors

    private constructor() {
        this.opened = null;
        this.writesSincePrune = 0;
    }

    // #endregion

    // #region Actions - Reading

    /** The image `tabId` last wore for the icon at `address`, else one another tab kept for it, or null. */
    public async stored(tabId: string, address: string): Promise<Uint8Array | null> {
        const db = await this.database();
        if (!db) return null;
        return new Promise((resolve) => {
            try {
                const store = db.transaction(TabIconStore.storeName, "readonly").objectStore(TabIconStore.storeName);
                const own = store.get(tabId);
                own.onsuccess = (): void => {
                    const stored = own.result as StoredIcon | undefined;
                    if (stored && stored.address === address) {
                        resolve(stored.image);
                        return;
                    }
                    const shared = store.index("address").get(address);
                    shared.onsuccess = (): void => resolve((shared.result as StoredIcon | undefined)?.image ?? null);
                    shared.onerror = (): void => resolve(null);
                };
                own.onerror = (): void => resolve(null);
            } catch {
                resolve(null);
            }
        });
    }

    // #endregion

    // #region Actions - Keeping

    /** Keeps the image `tabId`'s page drew for the icon at `address`. */
    public async keep(tabId: string, address: string, image: Uint8Array): Promise<void> {
        const db = await this.database();
        if (!db) return;
        try {
            const value: StoredIcon = { tabId, address, image, updated: Date.now() };
            const transaction = db.transaction(TabIconStore.storeName, "readwrite");
            transaction.objectStore(TabIconStore.storeName).put(value);
            transaction.oncomplete = (): void => this.kept(db);
        } catch {
            // An image that can't be kept is drawn again when its page next loads.
        }
    }

    /** Forgets the images kept for `tabIds`, as a deleted Space's tabs leave nothing behind. */
    public async forget(tabIds: readonly string[]): Promise<void> {
        const db = await this.database();
        if (!db || tabIds.length === 0) return;
        try {
            const store = db.transaction(TabIconStore.storeName, "readwrite").objectStore(TabIconStore.storeName);
            for (const tabId of tabIds) store.delete(tabId);
        } catch {
            // An image left behind is pruned with the oldest once the store fills.
        }
    }

    /** Counts a kept image, and prunes the store once enough have been kept since it last did. */
    private kept(db: IDBDatabase): void {
        this.writesSincePrune += 1;
        if (this.writesSincePrune < TabIconStore.writesBetweenPrunes) return;
        this.writesSincePrune = 0;
        try {
            this.prune(db);
        } catch {
            // A store that can't be pruned now is pruned when the next window opens it.
        }
    }

    /** Forgets the images used longest ago once there are more than anyone keeps. */
    private prune(db: IDBDatabase): void {
        const transaction = db.transaction(TabIconStore.storeName, "readwrite");
        const store = transaction.objectStore(TabIconStore.storeName);
        const counted = store.count();
        counted.onsuccess = (): void => {
            let excess = counted.result - TabIconStore.keptCount;
            if (counted.result <= TabIconStore.maximumCount) return;
            store.index("updated").openCursor().onsuccess = (event): void => {
                const cursor = (event.target as IDBRequest<IDBCursorWithValue | null>).result;
                if (!cursor || excess <= 0) return;
                cursor.delete();
                excess -= 1;
                cursor.continue();
            };
        };
    }

    // #endregion

    // #region Actions - Opening

    /** The store's database, opened the first time anything asks, or null without storage. */
    private database(): Promise<IDBDatabase | null> {
        this.opened ??= new Promise((resolve) => {
            let request: IDBOpenDBRequest;
            try {
                request = indexedDB.open(TabIconStore.databaseName, 2);
            } catch {
                resolve(null);
                return;
            }
            request.onupgradeneeded = (): void => this.upgrade(request);
            request.onsuccess = (): void => {
                const db = request.result;
                this.prune(db);
                resolve(db);
            };
            // Without storage the window keeps icons only while it runs.
            request.onerror = (): void => resolve(null);
        });
        return this.opened;
    }

    /** Makes the store and its indexes, in the upgrade's own transaction, where an earlier version lacks them. */
    private upgrade(request: IDBOpenDBRequest): void {
        const db = request.result;
        const upgrading = request.transaction;
        const store =
            upgrading && db.objectStoreNames.contains(TabIconStore.storeName)
                ? upgrading.objectStore(TabIconStore.storeName)
                : db.createObjectStore(TabIconStore.storeName, { keyPath: "tabId" });
        if (!store.indexNames.contains("updated")) store.createIndex("updated", "updated");
        if (!store.indexNames.contains("address")) store.createIndex("address", "address");
    }

    // #endregion
}
