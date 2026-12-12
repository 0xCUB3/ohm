import {
    type AppPreferences,
    AppPreferencesStatics,
    type AuthenticationAsked,
    type Change,
    type DeviceAppearance,
    type DownloadApprovalAsked,
    type DownloadDestinationAsked,
    type DownloadState,
    type EngineRoster,
    type ExtensionInstallAsked,
    type ExtensionInstallState,
    type FilterLists,
    type InstalledExtension,
    type LinkPreferences,
    type OfferedWindowAdopted,
    type PagePreferences,
    PagePreferencesStatics,
    type PageState,
    type PermissionAsked,
    type ScriptDialogAsked,
    type SearchCatalogChanged,
    type SessionState,
    type SetupDraft,
    type SetupFinished,
    type SetupFlowState,
    type ShortcutsChanged,
    type SiteContentBlocking,
    type SitePermissionRecordState,
    type SpaceDeletionState,
    type SpaceDownloadPreferences,
    type SpaceLockChanged,
    type SpaceState,
    type TransientPagePromoted,
    type WebsiteDataRead,
    type WindowState,
    type WorkspaceKind,
} from "@ohm/contracts";

import { CoreStateChanges } from "./CoreStateChanges";
import { PlatformActionDelivery } from "./PlatformActionDelivery";

// #region Types

/** One workspace the core keeps open: the persistent session, private browsing, a borrowed one. */
export interface WorkspaceModel {
    readonly id: string;
    readonly kind: WorkspaceKind;
    readonly spaces: ReadonlyMap<string, SpaceState>;
    readonly order: readonly string[];
    readonly defaultSpaceId: string | null;
    /** The app's preferences, kept by the workspace that keeps them, or the defaults elsewhere. */
    readonly appPreferences: AppPreferences;
    /** The Spaces whose deletion began and hasn't finished, which a launch carries on. */
    readonly spaceDeletions: readonly SpaceDeletionState[];
}

/** A question about a page that waits on the person until the core settles it. */
export type PagePrompt = ScriptDialogAsked | AuthenticationAsked | PermissionAsked;

/** Receives each non-empty batch the core applied to the read model. */
export type CoreStateListener = (changes: readonly Change[], updatedReadModel: boolean) => void;

// #endregion

/**
 * The interface's read model, which only the core's changes update. Each
 * entity is replaced, never edited, so a view that holds one sees exactly the
 * value it rendered, and `version` advances once for each batch applied.
 */
export class CoreState {
    // #region Variables

    public workspaces = new Map<string, WorkspaceModel>();
    public windows = new Map<string, WindowState>();
    public pages = new Map<string, PageState>();
    /** The device's page preferences, as last published by the core. */
    public pagePreferences: PagePreferences = PagePreferencesStatics.default;
    /** Advances when the core changes a site's saved zoom. */
    public siteZoomRevision = 0;
    /**
     * Each Space's access as the core last published it, by Space: whether
     * this process holds the grant that shows it, and whether a request to
     * unlock it waits on the device's owner. A Space that asks for
     * authentication and has none here is locked.
     */
    public spaceAccess = new Map<string, SpaceLockChanged>();
    /** The questions about pages that wait on the person, by prompt, in the order asked. */
    public prompts = new Map<string, PagePrompt>();
    /** Every profile's downloads, in the core's order, newest first. */
    public downloads: readonly DownloadState[] = [];
    /** The risky downloads that wait on the person's approval, by prompt, in the order asked. */
    public downloadApprovalPrompts = new Map<string, DownloadApprovalAsked>();
    /** The downloads that wait for a place for their file, by prompt, in the order asked. */
    public downloadDestinationPrompts = new Map<string, DownloadDestinationAsked>();
    /** Where each Space's downloads go on this device; a Space that keeps the Downloads folder is left out. */
    public downloadPreferences: readonly SpaceDownloadPreferences[] = [];
    public engines: EngineRoster | null = null;
    /** The keys each command this device offers answers to, in catalog order. */
    public shortcuts: ShortcutsChanged | null = null;
    /** The search providers the device offers and the defaults its Spaces follow. */
    public search: SearchCatalogChanged | null = null;
    /** How links open on this device: Peek, Quick Windows, routes and the link behaviours Settings shows. */
    public links: LinkPreferences | null = null;
    /** How Ohm looks on this device, as the core last published it, or null before it has. */
    public appearance: DeviceAppearance | null = null;
    /** Advances with every change to any Space's site permission choices, which the core answers by question. */
    public sitePermissionRevision = 0;
    /** The extensions each profile's engine lists, by profile, as the core last published them. */
    public installedExtensions = new Map<string, readonly InstalledExtension[]>();
    /** Each extension install, by install, as it last moved on. */
    public extensionInstalls = new Map<string, ExtensionInstallState>();
    /** The questions about installs that wait on the person, by prompt. */
    public extensionPrompts = new Map<string, ExtensionInstallAsked>();
    /** Ad blocking's level, its filter lists, the person's own lists and filters, as the core last published them. */
    public filterLists: FilterLists | null = null;
    /** The sites where ad blocking blocks nothing, with the Space that turned each off. */
    public blockingSites: readonly SiteContentBlocking[] = [];
    /** The last finish and the Space it names for Getting Started. */
    public setupFinished: SetupFinished | null = null;
    /** Setup under way: its entry, step and phase, as the core last published it, or null with none open. */
    public setupFlow: SetupFlowState | null = null;
    /** The Spaces Setup is shaping, which take effect when it finishes, or null with no draft. */
    public setupDraft: SetupDraft | null = null;
    /** Whether this device has finished setup, once the core has said. */
    public setupCompleted: boolean | null = null;
    /** The choices each Space keeps for sites, by Space, as the core last published them. */
    public sitePermissions = new Map<string, readonly SitePermissionRecordState[]>();
    /** The sites each read of website data found, by its request. */
    public websiteDataReads = new Map<string, WebsiteDataRead>();
    /** Whether each data deletion the core finished erased everything, by its request. */
    public deletions = new Map<string, boolean>();
    /**
     * How many data deletions have ended, whoever started them, which a list
     * of what sites keep follows, since a deletion a menu chose names a
     * request only the core knows.
     */
    public deletionsEnded = 0;
    /** The transient pages, a Peek's or a Quick Window's, kept as tabs, by page. */
    public promotedTransientPages = new Map<string, TransientPagePromoted>();
    /** The transient pages their page or engine closed. */
    public closedTransientPages = new Set<string>();
    /**
     * Adopted Quick Window pages, by page ID, with the frame that took each
     * page once the opener hands it over.
     */
    public adoptedWindows = new Map<string, OfferedWindowAdopted>();
    /** What the core asks this document's window to perform, which it hands over once each batch is applied. */
    public readonly platformActions = new PlatformActionDelivery();
    public version = 0;

    private readonly listeners = new Set<CoreStateListener>();
    private readonly changes: CoreStateChanges;
    private applyingDepth = 0;

    // #endregion

    // #region Constructors

    /** Creates an empty read model ready to apply published core change batches. */
    public constructor() {
        this.changes = new CoreStateChanges(this);
    }

    // #endregion

    // #region Actions - Read model

    /**
     * Applies a batch the core published, in order, then tells every listener
     * once with that batch, and then has the window perform what the batch
     * asked of it once the outermost batch's listeners have finished.
     */
    public apply(changes: readonly Change[]): void {
        if (changes.length === 0) return;
        this.applyingDepth++;
        try {
            const updatedReadModel = this.changes.applyBatch(changes);
            this.version++;
            for (const listener of this.listeners) this.notify(listener, changes, updatedReadModel);
        } finally {
            this.applyingDepth--;
        }
        if (this.applyingDepth === 0) this.platformActions.deliver();
    }

    /** Subscribes `listener` to each non-empty applied batch; returns the callback that unsubscribes it. */
    public subscribe(listener: CoreStateListener): () => void {
        this.listeners.add(listener);
        return (): void => {
            this.listeners.delete(listener);
        };
    }

    /** Looks up a Space by its owning workspace and Space identifiers. */
    public space(workspaceId: string, spaceId: string): SpaceState | undefined {
        return this.workspaces.get(workspaceId)?.spaces.get(spaceId);
    }

    /** Keeps whether the deletion `requestId` erased everything, and counts it as ended. */
    public endDeletion(requestId: string, deleted: boolean): void {
        this.deletions.set(requestId, deleted);
        this.deletionsEnded += 1;
    }

    /** Replaces `spaceId` inside `workspaceId` with the copy returned by `edit`, if both exist. */
    public replaceSpace(workspaceId: string, spaceId: string, edit: (space: SpaceState) => SpaceState): void {
        const workspace = this.workspaces.get(workspaceId);
        const space = workspace?.spaces.get(spaceId);
        if (!workspace || !space) return;
        const spaces = new Map(workspace.spaces);
        spaces.set(spaceId, edit(space));
        this.workspaces.set(workspaceId, { ...workspace, spaces });
    }

    /** Records an opened workspace and its initial Spaces, preferences, and in-flight Space deletions. */
    public openSession(workspaceId: string, kind: WorkspaceKind, session: SessionState): void {
        this.workspaces.set(workspaceId, {
            id: workspaceId,
            kind,
            spaces: new Map(session.spaces.map((space) => [space.id, space])),
            order: session.spaces.map((space) => space.id),
            defaultSpaceId: session.defaultSpaceId,
            appPreferences: session.appPreferences ?? AppPreferencesStatics.default,
            spaceDeletions: session.spaceDeletions,
        });
    }

    private notify(listener: CoreStateListener, changes: readonly Change[], updatedReadModel: boolean): void {
        try {
            listener(changes, updatedReadModel);
        } catch (error: unknown) {
            globalThis.reportError(error);
        }
    }

    // #endregion
}
