import type { ContentBridge, CosmeticFilters } from "@ohm/contracts";

import { type CoreReply, CoreStatus, type CoreTransport } from "./CoreTransport";
import { DefaultBrowserOutcome, type DefaultBrowserState } from "./DefaultBrowserOutcome";
import { type OwnerVerification, OwnerVerificationOutcome } from "./OwnerVerificationOutcome";
import { ReplyStatus } from "./ReplyStatus";
import { ShellChannel, type ShellHostReceiver } from "./ShellChannel";
import type { ShellCloseReason } from "./ShellCloseReason";
import type { ShellEditCommand } from "./ShellEditCommand";
import type { ShellNoticeKind } from "./ShellEngineNoticeKind";
import { type ShellInstallReport, ShellInstallResult } from "./ShellInstallResult";
import type {
    ShellBlankWindow,
    ShellDeferredLaunch,
    ShellExternalApplication,
    ShellFetched,
    ShellFileFilter,
    ShellFrame,
    ShellHello,
    ShellHistorySwipe,
    ShellLinkBounds,
    ShellLinkPull,
    ShellLoginOffer,
    ShellPasswordFilter,
    ShellPasswordImportPreview,
    ShellPasswordImportResult,
    ShellPasswordList,
    ShellPasswordSelection,
    ShellSavedFile,
    ShellSessionRecovery,
    ShellShare,
    ShellShortcut,
    ShellSidePanel,
    ShellUpdateSettings,
    ShellWheel,
} from "./ShellModels";
import type { ShellPageMenu } from "./ShellPageMenu";
import type { ShellPasswordAction } from "./ShellPasswordAction";
import { ShellRequest } from "./ShellRequest";
import { type ShellUpdateInstall, ShellUpdateOutcome } from "./ShellUpdateOutcome";
import { type ShellWindowAction, ShellWindowCommand } from "./ShellWindowCommand";
import { ShellWindowKind } from "./ShellWindowKind";
import type { ShellWindowMaterial } from "./ShellWindowMaterial";

// #region Types

/** One app command on the taskbar. No browsing state is sent to the system. */
interface ShellTaskbarCommand {
    readonly command: string;
    readonly title: string;
}

interface HelloPayload {
    readonly window: string;
    readonly userData: string;
    readonly frame?: ShellFrame;
    readonly launch?: boolean;
    readonly defersBrowser?: boolean;
    readonly wheelPhases?: boolean;
    readonly passwordManagement?: boolean;
    readonly passwordFiles?: boolean;
    readonly addresses?: boolean;
    readonly paymentCards?: boolean;
    readonly kind?: string;
    readonly quick?: string;
    readonly blank?: ShellBlankWindow;
}

interface AddressesPayload {
    readonly urls?: readonly string[];
}

interface SaveFilePayload {
    readonly saved?: boolean;
    readonly path?: string | null;
}

interface PathPayload {
    readonly path?: string | null;
}

interface ClipboardTextPayload {
    readonly text?: string;
}

interface FullScreenPayload {
    readonly fullscreen?: boolean;
}

interface WindowLocation {
    readonly window?: string;
}

interface QuickWindowPayload {
    readonly window?: string;
}

interface SessionRecoveryPayload {
    readonly directory?: string;
    readonly checkpoint?: number | null;
}

interface LaunchOpensPayload {
    readonly urls?: string[];
    readonly stack?: string[];
}

interface UpdateFeedPayload {
    readonly text?: string | null;
}

// #endregion

/**
 * The bridge Ohm's Chromium gives the interface it draws: the core lives
 * in the browser process, the engine is Chromium's own binding, and each
 * window's pages are surface embeds the interface places itself. Calls are
 * WebUI messages carrying the contract's bytes, base64 encoded.
 */
export class ShellTransport implements CoreTransport, ShellHostReceiver {
    // #region Variables

    /** Redacted login prompts for this window. */
    private passwordManagementAvailable = false;
    private passwordFilesAvailable = false;
    private addressesAvailable = false;
    private paymentCardsAvailable = false;

    /** Whether the host can open the protected Payment Cards page in this window. */
    public get supportsPaymentCards(): boolean {
        return this.paymentCardsAvailable;
    }

    /** Whether the host can open the protected Addresses editor in this window. */
    public get supportsAddresses(): boolean {
        return this.addressesAvailable;
    }

    /** Whether this isolated native host can open password management. */
    public get supportsPasswordManagement(): boolean {
        return this.passwordManagementAvailable;
    }

    /** Whether the native host owns verified password-file actions. */
    public get supportsPasswordFiles(): boolean {
        return this.passwordFilesAvailable;
    }

    public onLoginOffer: ((page: string, zoom: number, offer: ShellLoginOffer | null) => void) | undefined;
    public onReplaceEngineAutofillPage: ((page: string, empty: boolean) => void) | undefined;
    public onLoginKey: ((action: string) => void) | undefined;

    /** The batch a wake drained: what the core changed on its own. */
    public onChanges?: (reply: CoreReply) => void;

    /** A command the core issued to an engine the interface registered. */
    public onCommand?: (engine: bigint, command: Uint8Array) => void;

    /** Presentation bytes pushed by Chromium's engine binding. */
    public onPresentation?: (presentation: Uint8Array, linkBounds: ShellLinkBounds | null) => void;

    /** A page's engine reports the factor it shows. */
    public onLinkPull?: (report: ShellLinkPull) => void;
    /** A history swipe was offered by the page surface. */
    public onHistorySwipe?: (report: ShellHistorySwipe) => void;

    public onPageZoom?: (pageId: string, factor: number) => void;
    public onPageZoomStep?: (pageId: string, zoomIn: boolean) => void;
    public onSidePanelsChanged?: () => void;

    /** A Chromium feature Ohm does not offer yet, identified by its `UnavailableFeature` index. */
    public onUnavailable?: (feature: number) => void;

    /** Chromium showed a toast, such as "Link copied", which the window shows as a notice. */
    public onNotice?: (message: string, kind: ShellNoticeKind) => void;

    /** A key the shell claimed, by the command it runs. */
    public onShortcut?: (command: string) => void;

    /**
     * A focused page kept the keys of `command`, which runs on a second press;
     * null once that is over, by a second press or a key the page let go.
     */
    public onPageKept?: (command: string | null) => void;

    /**
     * The window was asked to close, for `reason`. `last` says no other
     * browser window stays open; `stack` is every window's identity, front
     * first; `pages` are the pages the window shows. The interface answers
     * with `close`, or the window closes on its own after a moment; while it
     * asks the person first, it holds the close (`holdClose`) and then closes
     * or keeps the window (`cancelClose`).
     */
    public onCloseRequested?: (
        last: boolean,
        stack: readonly string[],
        pages: readonly string[],
        reason: ShellCloseReason,
    ) => void;

    /** A precision touchpad's scroll over the interface, with its phases. */
    public onWheel?: (wheel: ShellWheel) => void;

    /**
     * Links and documents' file addresses another app handed Ohm while it
     * runs, as Windows gave them to a launch, with how the windows stack,
     * front first. The window in use hears them.
     */
    public onExternalApplication?: (offer: ShellExternalApplication) => void;
    public onOpenExternal?: (urls: readonly string[], stack: readonly string[]) => void;

    /** How much of the update being downloaded has arrived, in bytes. */
    public onUpdateProgress?: (received: number, total: number) => void;

    /**
     * A page this window shows opened its context menu, which the window
     * draws and answers with `pageMenu`. Without a listener the menu closes
     * at once.
     */
    public onPageMenu?: (menu: ShellPageMenu) => void;

    private readonly channel: ShellChannel;
    private readonly frameListeners = new Set<() => void>();
    private readonly waitingAddresses: string[] = [];
    private currentFrame: ShellFrame = { maximized: false, fullscreen: false, active: true };
    private openAddressesListener: ((urls: readonly string[]) => void) | undefined;

    /** The window's state now, for drawing its buttons. */
    public get frame(): ShellFrame {
        return this.currentFrame;
    }

    /** Whether this WebUI can put a PNG on the system clipboard. */
    public get canCopyImage(): boolean {
        return typeof ClipboardItem !== "undefined" && !!navigator.clipboard?.write;
    }

    /**
     * Addresses this window opens in new tabs, as the private window opens
     * those Open Page in Private Window asks for while it is open. Any that
     * arrive before the window listens wait for it.
     */
    public get onOpenAddresses(): ((urls: readonly string[]) => void) | undefined {
        return this.openAddressesListener;
    }

    public set onOpenAddresses(listener: ((urls: readonly string[]) => void) | undefined) {
        this.openAddressesListener = listener;
        if (listener && this.waitingAddresses.length > 0) listener(this.waitingAddresses.splice(0));
    }

    // #endregion

    // #region Constructors

    /** Connects to Ohm's Chromium WebUI channel and installs its host callbacks. */
    public constructor(channel: ShellChannel = new ShellChannel()) {
        this.channel = channel;
        this.channel.bind(this);
    }

    // #endregion

    // #region Actions - Availability

    /** Whether the interface runs inside Ohm's Chromium. */
    public static available(): boolean {
        return ShellChannel.isAvailable();
    }

    // #endregion

    // #region Actions - Core

    /** Introduces this interface document to the shell and reads its window identity and state. */
    public async hello(): Promise<ShellHello> {
        const reply = await this.channel.call(ShellRequest.hello);
        ReplyStatus.from(reply.status).verifyOk(reply, ShellRequest.hello.name);
        const payload = this.channel.decodeJson<HelloPayload>(reply.bytes);
        this.passwordManagementAvailable = payload.passwordManagement === true;
        this.passwordFilesAvailable = payload.passwordFiles === true;
        this.addressesAvailable = payload.addresses === true;
        this.paymentCardsAvailable = payload.paymentCards === true;
        if (payload.frame) this.setFrame(payload.frame);
        return {
            ...payload,
            kind: ShellWindowKind.named(payload.kind),
            quick: payload.quick ?? null,
            blank: payload.blank ?? null,
        };
    }

    /** Hears every change to `frame`; answers the call that stops it. */
    public subscribeFrame(listener: () => void): () => void {
        this.frameListeners.add(listener);
        return (): void => {
            this.frameListeners.delete(listener);
        };
    }

    /** Hands the shell the keys this window binds now, replacing earlier ones. */
    public shortcuts(shortcuts: readonly ShellShortcut[]): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.shortcuts, JSON.stringify(shortcuts));
    }

    /** Creates the native core in the browser process using `fingerprint` and `configuration`. */
    public create(fingerprint: Uint8Array, configuration: Uint8Array): Promise<CoreReply> {
        return this.channel.callTwo(
            ShellRequest.create,
            this.channel.encodeBytes(fingerprint),
            this.channel.encodeBytes(configuration),
        );
    }

    /** Dispatches an encoded intent to the browser-process core. */
    public dispatch(intent: Uint8Array, signal?: AbortSignal): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.dispatch, this.channel.encodeBytes(intent), signal);
    }

    /** Moves a shown page and publishes its core placement in the same host call. */
    public handoffPage(pageId: string, sourceWindowId: string, destinationWindowId: string): Promise<CoreReply> {
        return this.channel.callMany(ShellRequest.handoffPage, [pageId, sourceWindowId, destinationWindowId]);
    }

    /** Sends an encoded query to the browser-process core. */
    public query(query: Uint8Array, signal?: AbortSignal): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.query, this.channel.encodeBytes(query), signal);
    }

    /** The shell drains the core itself on every wake and sends the batch. */
    public drain(): Promise<CoreReply> {
        return Promise.resolve({ status: CoreStatus.ok, bytes: Uint8Array.of(0) });
    }

    /** No-op on the shell transport, which ends each turn after its own wake drain. */
    public endTurn(): Promise<CoreReply> {
        return Promise.resolve({ status: CoreStatus.ok, bytes: new Uint8Array() });
    }

    /** Registers Chromium's native engine binding with the core. */
    public registerEngine(fingerprint: Uint8Array, registration: Uint8Array): Promise<CoreReply> {
        return this.channel.callTwo(
            ShellRequest.registerEngine,
            this.channel.encodeBytes(fingerprint),
            this.channel.encodeBytes(registration),
        );
    }

    /** Unsupported on the shell transport, where Chromium's binding reports directly. */
    public report(): Promise<CoreReply> {
        throw new Error("Chromium's binding reports to the core itself.");
    }

    /** Unsupported on the shell transport, where Chromium's binding asks directly. */
    public ask(): Promise<CoreReply> {
        throw new Error("Chromium's binding asks the core itself.");
    }

    /** A page request, answered by the page's binding at once. */
    public request(request: Uint8Array, signal?: AbortSignal): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.request, this.channel.encodeBytes(request), signal);
    }

    /** Installs an embedded bridge the host allows for the named page. */
    public async installPageBridge(page: string, bridge: ContentBridge): Promise<boolean> {
        const reply = await this.channel.callTwo(ShellRequest.installPageBridge, page, bridge.name);
        return ReplyStatus.from(reply.status).isOk && reply.bytes[0] === 1;
    }

    /** Applies the core's cosmetic filters to the document that requested them. */
    public applyPageCosmetics(page: string, document: string, filters: CosmeticFilters): Promise<CoreReply> {
        const payload = {
            blocks: filters.blocks,
            style: filters.style,
            procedural: filters.procedural,
            collapse: filters.collapse,
        };
        return this.channel.callMany(ShellRequest.applyPageCosmetics, [page, document, JSON.stringify(payload)]);
    }

    /** Starts the element picker in the page's current main document. */
    public beginElementPicker(
        page: string,
        document: string,
        accent: string,
        fromContextMenu: boolean,
    ): Promise<CoreReply> {
        return this.channel.callMany(ShellRequest.pickPageElement, [
            page,
            document,
            "begin",
            JSON.stringify({ accent, fromContextMenu }),
        ]);
    }

    /** Delivers a known picker command to the page's current main document. */
    public commandElementPicker(page: string, document: string, command: string): Promise<CoreReply> {
        return this.channel.callMany(ShellRequest.pickPageElement, [page, document, command, ""]);
    }

    public async listPasswords(space: string, filter: ShellPasswordFilter): Promise<ShellPasswordList> {
        const reply = await this.channel.callMany(ShellRequest.listPasswords, [space, JSON.stringify(filter)]);
        ReplyStatus.from(reply.status).verifyOk(reply, ShellRequest.listPasswords.name);
        return this.channel.decodeJson<ShellPasswordList>(reply.bytes);
    }

    public async managePasswords(action: ShellPasswordAction, selection: ShellPasswordSelection): Promise<boolean> {
        const reply = await this.channel.callMany(ShellRequest.managePasswords, [
            action.name,
            JSON.stringify(selection),
        ]);
        const status = ReplyStatus.from(reply.status);
        if (reply.status === CoreStatus.empty) return false;
        status.verifyOk(reply, ShellRequest.managePasswords.name);
        return true;
    }

    /** Lets the native picker and verification flow produce a redacted review for this Space. */
    public async importPasswords(space: string, signal: AbortSignal): Promise<ShellPasswordImportPreview | null> {
        const reply = await this.channel.callOne(ShellRequest.importPasswords, space, signal);
        if (reply.status === CoreStatus.empty) return null;
        ReplyStatus.from(reply.status).verifyOk(reply, ShellRequest.importPasswords.name);
        return this.channel.decodeJson<ShellPasswordImportPreview>(reply.bytes);
    }

    /** Exports selected revisions or the entire selected Space through the native host. */
    public async exportPasswords(selection: ShellPasswordSelection): Promise<boolean> {
        const reply = await this.channel.callMany(ShellRequest.exportPasswords, [
            selection.space,
            JSON.stringify(selection),
        ]);
        if (reply.status === CoreStatus.empty) return false;
        ReplyStatus.from(reply.status).verifyOk(reply, ShellRequest.exportPasswords.name);
        return true;
    }

    /** Shows the account's passwords in the protected native panel. */
    public async comparePasswordImport(review: string, account: number, signal: AbortSignal): Promise<void> {
        const reply = await this.channel.callMany(
            ShellRequest.comparePasswordImport,
            [review, String(account)],
            signal,
        );
        if (reply.status === CoreStatus.empty) return;
        ReplyStatus.from(reply.status).verifyOk(reply, ShellRequest.comparePasswordImport.name);
    }

    /** Applies the reviewed file's selected rows after native verification. */
    public async commitPasswordImport(
        review: string,
        rows: readonly number[],
        signal: AbortSignal,
    ): Promise<ShellPasswordImportResult | null> {
        const reply = await this.channel.callMany(
            ShellRequest.commitPasswordImport,
            [review, JSON.stringify(rows)],
            signal,
        );
        if (reply.status === CoreStatus.empty) return null;
        ReplyStatus.from(reply.status).verifyOk(reply, ShellRequest.commitPasswordImport.name);
        return this.channel.decodeJson<ShellPasswordImportResult>(reply.bytes);
    }

    /** Drops the native review and any pending file operation for this document. */
    public async cancelPasswordImport(): Promise<void> {
        await this.channel.call(ShellRequest.cancelPasswordImport);
    }

    /** Chooses a redacted offer by handle, or dismisses it. */
    public async answerLogin(choice: string | null): Promise<boolean> {
        const reply = await this.channel.callOne(ShellRequest.answerLogin, choice ?? "");
        return ReplyStatus.from(reply.status).isOk;
    }

    /** Opens the native Payment Cards page. The shell handles all card entry and verification. */
    public async managePaymentCards(): Promise<boolean> {
        const reply = await this.channel.call(ShellRequest.managePaymentCards);
        return ReplyStatus.from(reply.status).isOk;
    }

    /** Opens the native Addresses page without exchanging any address fields. */
    public async manageAddresses(): Promise<boolean> {
        const reply = await this.channel.call(ShellRequest.manageAddresses);
        return ReplyStatus.from(reply.status).isOk;
    }

    // #endregion

    // #region Actions - Window and Platform

    /** The surface embed identity of a page's contents, or empty without one. */
    public async embed(page: string, signal?: AbortSignal): Promise<string> {
        const reply = await this.channel.callOne(ShellRequest.embed, page, signal);
        return this.channel.decodeText(reply.bytes);
    }

    /** The docked inspector's surface for a page this window shows. */
    public async inspectorSurface(pageId: string, signal: AbortSignal): Promise<string> {
        const reply = await this.channel.callOne(ShellRequest.inspectorSurface, pageId, signal);
        return this.channel.decodeText(reply.bytes);
    }

    /** Supplies the core's device-wide spelling preference before the first pages open. */
    public async configurePageSpelling(enabled: boolean): Promise<void> {
        const reply = await this.channel.callOne(ShellRequest.configurePageSpelling, enabled);
        if (!ReplyStatus.from(reply.status).isOk) throw new Error("Ohm could not configure page spelling.");
    }

    /** Reads a live page's factor and starts receiving its future engine zoom changes. */
    public async pageZoom(pageId: string): Promise<number | null> {
        const reply = await this.channel.callOne(ShellRequest.pageZoom, pageId);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        return this.channel.decodeJson<number | null>(reply.bytes);
    }

    /** Runs a named Reader operation. The engine keeps the article in the page. */
    public async readerMode(
        request: ShellRequest,
        pageId: string,
        documentKey: string,
    ): Promise<{ readonly key: string; readonly isActive: boolean } | false | null> {
        const reply = await this.channel.callTwo(request, pageId, documentKey, AbortSignal.timeout(5000));
        if (!ReplyStatus.from(reply.status).isOk) return null;
        return this.channel.decodeJson<{ readonly key: string; readonly isActive: boolean } | false | null>(
            reply.bytes,
        );
    }

    /** Lets Windows see the interface's maximize button as part of its native caption. */
    public maximizeButtonBounds(bounds: DOMRectReadOnly | null): Promise<CoreReply> {
        const coordinates = bounds ? [bounds.x, bounds.y, bounds.width, bounds.height].map(String) : [];
        return this.channel.callMany(ShellRequest.maximizeButtonBounds, coordinates);
    }

    /** Mirrors the core's aggregate download progress on the taskbar button. */
    public taskbarProgress(isTransferring: boolean, fraction: number | null): Promise<CoreReply> {
        return this.channel.callTwo(ShellRequest.taskbarProgress, isTransferring ? "1" : "0", String(fraction ?? ""));
    }

    /** Publishes the core's jump-list tasks once this window can run their commands. */
    public taskbarCommands(commands: readonly ShellTaskbarCommand[]): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.taskbarCommands, JSON.stringify(commands));
    }

    /** Acts on this window, or opens a new one. */
    public window(action: ShellWindowAction): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.window, action);
    }

    /**
     * Where the file of the download `prompt` asks about goes: `directory`,
     * the Space's own download folder, or the Downloads folder without one,
     * under a name no file there has; or the person's choice in the system's
     * Save dialog when `asks`. Null when they cancel or no folder takes it;
     * `taken` when another window already answers the question.
     */
    public async downloadDestination(
        prompt: string,
        suggestedFilename: string,
        asks: boolean,
        directory: string | null = null,
    ): Promise<{ readonly path: string | null } | { readonly taken: true }> {
        const reply = await this.channel.callMany(ShellRequest.downloadDestination, [
            prompt,
            suggestedFilename,
            asks ? "1" : "0",
            directory ?? "",
        ]);
        if (!ReplyStatus.from(reply.status).isOk) return { path: null };
        return this.channel.decodeJson<{ readonly path: string | null } | { readonly taken: true }>(reply.bytes);
    }

    /**
     * Asks for documents to open in the system's Open dialog over this window,
     * titled `title`, offering the files `filters` describe, as the Mac's
     * Open File panel does. Answers their file addresses, none when the
     * person cancels or the engine can't ask.
     */
    public async openFiles(title: string, filters: readonly ShellFileFilter[]): Promise<readonly string[]> {
        return this.selectFiles(ShellRequest.openFiles, title, filters);
    }

    /** Offers one document in the system's Open dialog and answers its file address. */
    public async openFile(title: string, filters: readonly ShellFileFilter[]): Promise<string | null> {
        const [url] = await this.selectFiles(ShellRequest.openFile, title, filters);
        return url ?? null;
    }

    private async selectFiles(
        request: ShellRequest,
        title: string,
        filters: readonly ShellFileFilter[],
    ): Promise<readonly string[]> {
        const reply = await this.channel.callTwo(request, title, JSON.stringify(filters));
        if (!ReplyStatus.from(reply.status).isOk) return [];
        return this.channel.decodeJson<AddressesPayload>(reply.bytes).urls ?? [];
    }

    /**
     * Asks where to save `bytes` in the system's Save As dialog, suggesting
     * `suggestedName` in the Downloads folder as a file of `extension` (no
     * dot), which `description` names, and writes them there whole. A cancel
     * saves nothing, with no path; a failed write saves nothing at the chosen
     * path, leaving any file already there as it was.
     */
    public async saveFile(
        suggestedName: string,
        description: string,
        extension: string,
        bytes: Uint8Array,
    ): Promise<ShellSavedFile> {
        const reply = await this.channel.callMany(ShellRequest.saveFile, [
            suggestedName,
            description,
            extension,
            this.channel.encodeBytes(bytes),
        ]);
        if (!ReplyStatus.from(reply.status).isOk) return { saved: false, path: null };
        const answer = this.channel.decodeJson<SaveFilePayload>(reply.bytes);
        return { saved: answer.saved ?? false, path: answer.path ?? null };
    }

    /**
     * Asks for a folder in the system's dialog over this window, titled
     * `title`, starting in `start` or the Downloads folder. Answers its path,
     * or null when the person cancels.
     */
    public async chooseFolder(title: string, start: string | null = null): Promise<string | null> {
        const reply = await this.channel.callTwo(ShellRequest.chooseFolder, title, start ?? "");
        if (!ReplyStatus.from(reply.status).isOk) return null;
        return this.channel.decodeJson<PathPayload>(reply.bytes).path ?? null;
    }

    /**
     * The clipboard's text, as Paste and Go reads it when the palette opens;
     * null where it holds none or the engine can't say.
     */
    public async readClipboardText(): Promise<string | null> {
        const reply = await this.channel.call(ShellRequest.readClipboardText);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        const { text } = this.channel.decodeJson<ClipboardTextPayload>(reply.bytes);
        return text ? text : null;
    }

    /**
     * Prints a page this window shows, `pageId` or the page that has the
     * keyboard, through the engine's print preview, which also prints a
     * document that runs no script, such as a saved archive, and the PDF
     * viewer. Answers whether it started.
     */
    public async printPage(pageId: string | null = null): Promise<boolean> {
        const reply = await this.channel.callOne(ShellRequest.printPage, pageId ?? "");
        return ReplyStatus.from(reply.status).isOk;
    }

    /**
     * Runs an Edit menu command in a page this window shows: `pageId`, or the
     * page that has the keyboard. Answers whether a page took it.
     */
    public async editPage(command: ShellEditCommand, pageId: string | null = null): Promise<boolean> {
        const reply = await this.channel.callTwo(ShellRequest.editPage, command.name, pageId ?? "");
        return ReplyStatus.from(reply.status).isOk;
    }

    /**
     * Finishes the page menu `token` (`onPageMenu`): Chromium runs the row
     * whose token is `choice`, or nothing when it is null, and the page may
     * open its menu again.
     */
    public pageMenu(token: number, choice: string | null): Promise<CoreReply> {
        return this.channel.callTwo(ShellRequest.pageMenu, String(token), choice ?? "");
    }

    /**
     * Tells the shell which of this window's Spaces holds each profile, Space
     * by profile, which places the windows the engine opens for itself, such
     * as a page's popup, as the core's `EngineWindowPlacement` places them on
     * the Mac.
     */
    public placements(spaces: ReadonlyMap<string, string>): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.placements, JSON.stringify(Object.fromEntries(spaces)));
    }

    /** Asks the host to fetch the filter lists due from the core. */
    public async checkFilterLists(): Promise<void> {
        await this.channel.call(ShellRequest.checkFilterLists);
    }

    /** Fetches search suggestions over HTTPS, without cookies, stored credentials or cache. */
    public async fetchText(address: string): Promise<ShellFetched> {
        const reply = await this.channel.callOne(ShellRequest.fetchText, address);
        if (!ReplyStatus.from(reply.status).isOk) {
            return { status: 0, text: null, entityTag: null, lastModified: null, tooLarge: false };
        }
        return this.channel.decodeJson<ShellFetched>(reply.bytes);
    }

    /**
     * Runs the action of the extension `extensionId` for the page `pageId`, as
     * a click on its button does, opening its popup beside
     * `anchor`, the button's place in the interface.
     */
    public async runExtension(
        extensionId: string,
        pageId: string | null,
        anchor: { x: number; y: number; width: number; height: number },
        profileId: string,
    ): Promise<{ readonly ran: boolean; readonly popup: boolean; readonly panel: boolean }> {
        const reply = await this.channel.callMany(ShellRequest.runExtension, [
            extensionId,
            pageId ?? "",
            String(anchor.x),
            String(anchor.y),
            String(anchor.width),
            String(anchor.height),
            profileId,
        ]);
        if (!ReplyStatus.from(reply.status).isOk) return { ran: false, popup: false, panel: false };
        return this.channel.decodeJson<{ readonly ran: boolean; readonly popup: boolean; readonly panel: boolean }>(
            reply.bytes,
        );
    }

    /** Reads the extension surface owned by this page in this window. */
    public async sidePanelForPage(pageId: string): Promise<ShellSidePanel | null> {
        const reply = await this.channel.callOne(ShellRequest.sidePanelForPage, pageId);
        return ReplyStatus.from(reply.status).isOk ? this.channel.decodeJson<ShellSidePanel | null>(reply.bytes) : null;
    }

    /** Asks the host to create or reuse this extension's side-panel document. */
    public async openSidePanel(pageId: string, extensionId: string): Promise<boolean> {
        const reply = await this.channel.callTwo(ShellRequest.openSidePanel, pageId, extensionId);
        return ReplyStatus.from(reply.status).isOk && this.channel.decodeJson<boolean>(reply.bytes);
    }

    /** Dismisses this extension's document on its owning page. */
    public async closeSidePanel(pageId: string, extensionId: string): Promise<void> {
        await this.channel.callTwo(ShellRequest.closeSidePanel, pageId, extensionId);
    }

    /** The extension whose popup is open in this window. */
    public async shownExtensionPopup(): Promise<string | null> {
        const reply = await this.channel.callMany(ShellRequest.shownExtensionPopup, []);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        return this.channel.decodeText(reply.bytes) || null;
    }

    /** Closes this window's extension popup. */
    public async closeExtensionPopup(): Promise<void> {
        await this.channel.callMany(ShellRequest.closeExtensionPopup, []);
    }

    /** Shows a page's notification. Answers whether Windows reported a click. */
    public async showWebToast(
        token: string,
        title: string,
        body: string,
        origin: string,
        silent: boolean,
    ): Promise<boolean> {
        const reply = await this.channel.callMany(ShellRequest.showWebToast, [
            token,
            title,
            body,
            origin,
            String(silent),
        ]);
        return ReplyStatus.from(reply.status).isOk && this.channel.decodeJson<boolean>(reply.bytes);
    }

    /** Withdraws the notification the window posted under `token`. */
    public async closeWebToast(token: string): Promise<void> {
        await this.channel.callOne(ShellRequest.closeWebToast, token);
    }

    /**
     * Asks Windows Hello, over this window, whether the device's owner is here,
     * giving `reason`, as the Mac asks LocalAuthentication to unlock a Space:
     * verified; canceled, when the person dismissed it or ran out of tries;
     * busy, while another verification is up; or unavailable, where Windows
     * Hello is missing, not set up or not allowed, or the engine can't ask.
     * Aborting drops Ohm’s wait and any eventual reply.
     */
    public async verifyOwner(
        reason: string,
        signal?: AbortSignal,
        unlock?: { readonly spaceId: string; readonly requestId: string },
    ): Promise<OwnerVerification> {
        const args = this.supportsPasswordManagement && unlock ? [reason, unlock.spaceId, unlock.requestId] : [reason];
        const reply = await this.channel.callMany(ShellRequest.verifyOwner, args, signal);
        return OwnerVerificationOutcome.fromReply(reply, this.channel);
    }

    /**
     * Puts `text` on the clipboard. An address goes only as the core's
     * `LinkToCopy` answered it, so it leaves Ohm through Super Copy.
     */
    public copy(text: string): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.copy, text);
    }

    /** Captures the interface's failure view, bounded in the window's viewport coordinates. */
    public async captureFailure(pageId: string, bounds: DOMRectReadOnly): Promise<Uint8Array> {
        const request = ShellRequest.captureFailure;
        const reply = await this.channel.callMany(request, [
            pageId,
            String(Math.ceil(bounds.left)),
            String(Math.ceil(bounds.top)),
            String(Math.floor(bounds.right)),
            String(Math.floor(bounds.bottom)),
        ]);
        ReplyStatus.from(reply.status).verifyOk(reply, request.name);
        return reply.bytes;
    }

    /** Writes PNG bytes to the system clipboard from the privileged WebUI. */
    public async copyImage(image: Promise<Uint8Array>): Promise<void> {
        const png = "image/png";
        const blob = image.then((bytes) => new Blob([Uint8Array.from(bytes)], { type: png }));
        await navigator.clipboard.write([new ClipboardItem({ [png]: blob })]);
    }

    /**
     * Shows a page's certificate chain, leaf first, as its engine answered it
     * (`PageCertificates`), in the system's own certificate dialog.
     */
    public certificate(chain: readonly Uint8Array[]): Promise<CoreReply> {
        return this.channel.callMany(
            ShellRequest.certificate,
            chain.map((entry) => this.channel.encodeBytes(entry)),
        );
    }

    /** Hands a title, text, an address and files to the system's share sheet over this window. */
    public share(content: ShellShare): Promise<CoreReply> {
        return this.channel.callMany(ShellRequest.share, [
            content.title,
            content.text ?? "",
            content.address?.cleanedUrl ?? "",
            JSON.stringify(content.files ?? []),
        ]);
    }

    /** Opens a finished download's file in its app. */
    public openDownload(destination: string): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.openDownload, destination);
    }

    /** Shows a finished download's file in its folder. */
    public showDownload(destination: string): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.showDownload, destination);
    }

    /**
     * Quits Ohm once the core approved it (`PrepareToQuit`, then
     * `CloseReady` allowed): every window hears it closes, for the reason
     * `quit`, and none asks again, as the Mac's `BrowserMacQuit` finishes an
     * allowed quit.
     */
    public quit(): Promise<CoreReply> {
        return this.channel.call(ShellRequest.quit);
    }

    /**
     * Closes this window once the interface has told the core. A Quick Window
     * another app's link opened gives that app the focus back when it
     * `returnsFocus`; the private window names the profiles of its Spaces,
     * which the engine lets go of once it has gone.
     */
    public close(
        options: { readonly returnsFocus?: boolean; readonly releasesProfiles?: readonly string[] } = {},
    ): Promise<CoreReply> {
        return this.channel.callTwo(
            ShellRequest.window,
            ShellWindowCommand.close.name,
            JSON.stringify({
                returnFocus: options.returnsFocus ?? false,
                releasesProfiles: options.releasesProfiles ?? [],
            }),
        );
    }

    /**
     * Holds the close this window was asked for while it asks the person;
     * hold it again within a minute while still asking.
     */
    public holdClose(): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.window, ShellWindowCommand.holdClose.name);
    }

    /** Keeps this window open after a held close, and Ohm with it; the next close asks again. */
    public cancelClose(): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.window, ShellWindowCommand.cancelClose.name);
    }

    /**
     * Enters or leaves full screen, as the Mac's View > Enter Full Screen,
     * answering whether the window is now full screen, or null where the
     * engine can't. `frame` follows too.
     */
    public async toggleFullScreen(): Promise<boolean | null> {
        const reply = await this.channel.callOne(ShellRequest.window, ShellWindowCommand.fullscreen.name);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        return this.channel.decodeJson<FullScreenPayload>(reply.bytes).fullscreen ?? null;
    }

    /**
     * Brings every Ohm window in front of other apps' windows, keeping their
     * order, with this one on top, as the Mac's Window > Bring All to Front.
     */
    public bringAllToFront(): Promise<CoreReply> {
        return this.channel.callOne(ShellRequest.window, ShellWindowCommand.bringAllToFront.name);
    }

    /**
     * Opens a blank window: a browser window over a disposable workspace that
     * borrows the Space `spaceId` and its profile, as the Mac's temporary
     * window does.
     */
    public openBlankWindow(spaceId: string, profileId: string): Promise<CoreReply> {
        return this.channel.callMany(ShellRequest.window, [ShellWindowCommand.openBlank.name, spaceId, profileId]);
    }

    /** Asks the shell to draw the window's backdrop when the system can. */
    public async setWindowMaterial(backdrop: ShellWindowMaterial, dark: boolean): Promise<void> {
        await this.channel.callMany(ShellRequest.window, [
            ShellWindowCommand.material.name,
            backdrop.name,
            dark ? "dark" : "light",
        ]);
    }

    public async setLinkPullPreference(enabled: boolean): Promise<void> {
        await this.channel.callTwo(ShellRequest.window, ShellWindowCommand.linkPullPreference.name, String(enabled));
    }

    /** Resolves a captured pointer release against native windows. An empty answer is outside Ohm. */
    public async locateTabDrop(x: number, y: number): Promise<WindowLocation | null> {
        const reply = await this.channel.callMany(ShellRequest.window, [
            ShellWindowCommand.locateTabDrop.name,
            String(Math.round(x)),
            String(Math.round(y)),
        ]);
        return ReplyStatus.from(reply.status).isOk ? this.channel.decodeJson<WindowLocation>(reply.bytes) : null;
    }

    /** Opens the receiving frame at the recorded drop while the core transfers the tab. */
    public async openTabDropWindow(
        spaceId: string,
        profileId: string,
        x: number,
        y: number,
        anchorX: number,
        anchorY: number,
    ): Promise<string | null> {
        const reply = await this.channel.callMany(ShellRequest.window, [
            ShellWindowCommand.openTabDrop.name,
            spaceId,
            profileId,
            ...[x, y, anchorX, anchorY].map((value) => String(Math.round(value))),
        ]);
        return ReplyStatus.from(reply.status).isOk
            ? (this.channel.decodeJson<WindowLocation>(reply.bytes).window ?? null)
            : null;
    }

    /** Closes a receiving frame whose transfer the core refused. */
    public discardTabDropWindow(windowId: string): Promise<CoreReply> {
        return this.channel.callTwo(ShellRequest.window, ShellWindowCommand.discardTabDrop.name, windowId);
    }

    /**
     * Brings the one private window forward, or opens it, and has it open
     * `url` in a new tab when one is given, as the Mac's Open Page in Private
     * Window does.
     */
    public openPrivateWindow(url: string | null = null): Promise<CoreReply> {
        return this.channel.callTwo(ShellRequest.window, ShellWindowCommand.openPrivate.name, url ?? "");
    }

    /**
     * Opens a Quick Window showing `request`, which its own interface reads
     * back from `hello`, over this window, or for a link another app handed
     * Ohm (`fromApp`), over the window the person was in there. Answers the
     * new window's identity, or null when it could not open.
     */
    public async openQuickWindow(request: string, fromApp: boolean): Promise<string | null> {
        const reply = await this.channel.callMany(ShellRequest.window, [
            ShellWindowCommand.openQuick.name,
            request,
            fromApp ? "app" : "",
        ]);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        return this.channel.decodeJson<QuickWindowPayload>(reply.bytes).window ?? null;
    }

    /** Browser windows in their native stacking order, front first. */
    public async browserWindowStack(): Promise<readonly string[]> {
        const command = ShellWindowCommand.browserStack.name;
        const reply = await this.channel.callTwo(ShellRequest.window, command, "");
        ReplyStatus.from(reply.status).verifyOk(reply, command);
        return this.channel.decodeJson<LaunchOpensPayload>(reply.bytes).stack ?? [];
    }

    /** Reads the opens the launch's hidden routing interface is preparing. */
    public async deferredLaunch(): Promise<ShellDeferredLaunch> {
        const command = ShellWindowCommand.deferredLaunch.name;
        const reply = await this.channel.callTwo(ShellRequest.window, command, "");
        ReplyStatus.from(reply.status).verifyOk(reply, command);
        return this.channel.decodeJson<ShellDeferredLaunch>(reply.bytes);
    }

    /** Consumes the opens the routing interface read and closes its frame. */
    public async finishDeferredLaunch(): Promise<void> {
        const command = ShellWindowCommand.finishDeferredLaunch.name;
        const reply = await this.channel.callTwo(ShellRequest.window, command, "");
        ReplyStatus.from(reply.status).verifyOk(reply, command);
    }

    /** Shows the routing interface's frame as a browser window. Its pending opens stay queued. */
    public async showDeferredBrowser(): Promise<void> {
        const command = ShellWindowCommand.showDeferredBrowser.name;
        const reply = await this.channel.callTwo(ShellRequest.window, command, "");
        ReplyStatus.from(reply.status).verifyOk(reply, command);
    }

    /** Makes this launch's first window the saved window `window`. */
    public adoptWindow(window: string): Promise<CoreReply> {
        return this.channel.callTwo(ShellRequest.window, ShellWindowCommand.adopt.name, window);
    }

    /** Reopens the saved window `window` behind this one. */
    public reopenWindow(window: string): Promise<CoreReply> {
        return this.channel.callTwo(ShellRequest.window, ShellWindowCommand.reopen.name, window);
    }

    /** Brings the window in front, answering whether the shell still has it. */
    public async focusWindow(window = ""): Promise<boolean> {
        const reply = await this.channel.callTwo(ShellRequest.window, ShellWindowCommand.focus.name, window);
        return ReplyStatus.from(reply.status).isOk;
    }

    /**
     * Takes the links and documents a launch brought before a window could
     * open them, with how the windows stack, front first. From then on, while
     * this is the window in use, it hears the next ones in `onOpenExternal`.
     * An engine that predates this answers none.
     */
    public async takeLaunchOpens(): Promise<{ readonly urls: readonly string[]; readonly stack: readonly string[] }> {
        const reply = await this.channel.call(ShellRequest.launchOpens);
        if (!ReplyStatus.from(reply.status).isOk) return { urls: [], stack: [] };
        const answer = this.channel.decodeJson<LaunchOpensPayload>(reply.bytes);
        return { urls: answer.urls ?? [], stack: answer.stack ?? [] };
    }

    /** Takes the addresses queued for a private window once it can open them. */
    public async takeWindowOpens(): Promise<readonly string[]> {
        const reply = await this.channel.call(ShellRequest.windowOpens);
        if (!ReplyStatus.from(reply.status).isOk) return [];
        return this.channel.decodeJson<AddressesPayload>(reply.bytes).urls ?? [];
    }

    /**
     * Whether Windows opens links in Ohm, as the engine reads Windows'
     * choice for http and https. Null where the engine can't ask.
     */
    public async defaultBrowser(): Promise<DefaultBrowserState | null> {
        const reply = await this.channel.call(ShellRequest.defaultBrowser);
        return DefaultBrowserOutcome.fromReply(reply, this.channel);
    }

    /**
     * Opens Windows' Default apps settings on Ohm's own page, where the
     * person makes Ohm their browser; Windows lets no app do it for them.
     * Answers whether the settings opened.
     */
    public async openDefaultApps(): Promise<boolean> {
        const reply = await this.channel.call(ShellRequest.openDefaultApps);
        return ReplyStatus.from(reply.status).isOk;
    }

    /** This installed build's update settings, or null where Ohm isn't installed. */
    public async updateSettings(): Promise<ShellUpdateSettings | null> {
        const reply = await this.channel.call(ShellRequest.updateSettings);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        const settings = this.channel.decodeJson<Partial<ShellUpdateSettings>>(reply.bytes);
        return typeof settings.version === "string" &&
            typeof settings.build === "number" &&
            typeof settings.channel === "string" &&
            typeof settings.feedBase === "string"
            ? (settings as ShellUpdateSettings)
            : null;
    }

    /**
     * The update feed `name` (such as `appcast-windows.xml`) from the folder
     * the installed build's feeds are in, as text, or null when it didn't
     * arrive.
     */
    public async updateFeed(name: string): Promise<string | null> {
        const reply = await this.channel.callOne(ShellRequest.updateFeed, name);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        const { text } = this.channel.decodeJson<UpdateFeedPayload>(reply.bytes);
        return text ?? null;
    }

    /**
     * Downloads the installer at `url`, checks that it is `length` bytes and
     * carries `signature`, the Ed25519 signature of the key the installed build
     * trusts, then runs it and quits Ohm, which the installer opens again.
     * `onUpdateProgress` hears the download.
     */
    public async installUpdate(url: string, length: number, signature: string): Promise<ShellUpdateInstall> {
        const reply = await this.channel.callMany(ShellRequest.installUpdate, [url, String(length), signature]);
        return ShellUpdateOutcome.fromReply(reply, this.channel);
    }

    /** How the last update's install went, as this launch found it; none where Ohm isn't installed. */
    public async updateReport(): Promise<ShellInstallReport> {
        const reply = await this.channel.call(ShellRequest.updateReport);
        return ShellInstallResult.fromReply(reply, this.channel);
    }

    // #endregion

    // #region Actions - Session Recovery

    /**
     * Where the core keeps the session, and when its recovery checkpoint was
     * saved, for a launch whose core could not open it, as the Mac's
     * `BrowserSessionRecovery` reads them. Null where the engine can't say.
     */
    public async sessionRecovery(): Promise<ShellSessionRecovery | null> {
        const reply = await this.channel.call(ShellRequest.sessionRecovery);
        if (!ReplyStatus.from(reply.status).isOk) return null;
        const answer = this.channel.decodeJson<SessionRecoveryPayload>(reply.bytes);
        if (typeof answer.directory !== "string") return null;
        return {
            directory: answer.directory,
            checkpoint: typeof answer.checkpoint === "number" ? new Date(answer.checkpoint) : null,
        };
    }

    /**
     * Puts the recovery checkpoint in place of the session file
     * (`ohm_app_restore`), with the schema's `fingerprint` and an encoded
     * `AppConfiguration` naming the storage directory. Only a launch whose
     * core could not open its session may; `OhmKernel.restoreRecoveryCheckpoint`
     * encodes both and reads the rejection.
     */
    public restoreSession(
        fingerprint: Uint8Array,
        configuration: Uint8Array,
        signal?: AbortSignal,
    ): Promise<CoreReply> {
        return this.channel.callTwo(
            ShellRequest.restoreSession,
            this.channel.encodeBytes(fingerprint),
            this.channel.encodeBytes(configuration),
            signal,
        );
    }

    /** Opens the folder the core keeps the session in, as the Mac's Show Saved Files does. */
    public showSavedFiles(): Promise<CoreReply> {
        return this.channel.call(ShellRequest.showSavedFiles);
    }

    // #endregion

    // #region Actions - Receiving

    /** Forwards a core-initiated change batch from the shell. */
    public deliverChanges(reply: CoreReply): void {
        this.onChanges?.(reply);
    }

    /** Forwards engine presentation bytes from the shell. */
    public deliverPresentation(bytes: Uint8Array, linkBounds: ShellLinkBounds | null): void {
        this.onPresentation?.(bytes, linkBounds);
    }

    /** Forwards the page's reported engine zoom. */
    public deliverLinkPull(report: ShellLinkPull): void {
        this.onLinkPull?.(report);
    }

    /** Delivers a history swipe to the window that embeds its source. */
    public deliverHistorySwipe(report: ShellHistorySwipe): void {
        this.onHistorySwipe?.(report);
    }

    public deliverSidePanelsChanged(): void {
        this.onSidePanelsChanged?.();
    }

    public deliverPageZoom(pageId: string, factor: number): void {
        this.onPageZoom?.(pageId, factor);
    }

    public deliverPageZoomStep(pageId: string, zoomIn: boolean): void {
        this.onPageZoomStep?.(pageId, zoomIn);
    }

    /** Forwards an unavailable-feature notification from the shell. */
    public deliverUnavailable(feature: number): void {
        this.onUnavailable?.(feature);
    }

    /** Updates the cached window frame state and notifies subscribed listeners. */
    public deliverWindowState(state: ShellFrame): void {
        this.setFrame(state);
    }

    /** Forwards a claimed keyboard shortcut command from the shell. */
    public deliverShortcut(command: string): void {
        this.onShortcut?.(command);
    }

    /** Forwards a page-kept shortcut hint update from the shell. */
    public deliverPageKept(command: string | null): void {
        this.onPageKept?.(command);
    }

    /** Forwards a window close request from the shell, with why it came. */
    public deliverCloseRequested(
        last: boolean,
        stack: readonly string[],
        pages: readonly string[],
        reason: ShellCloseReason,
    ): void {
        this.onCloseRequested?.(last, stack, pages, reason);
    }

    /** Forwards an engine toast notice from the shell. */
    public deliverNotice(message: string, kind: ShellNoticeKind): void {
        this.onNotice?.(message, kind);
    }

    /** Forwards a precision touchpad scroll phase sample from the shell. */
    public deliverWheel(wheel: ShellWheel): void {
        this.onWheel?.(wheel);
    }

    /** Answers the source document's hand-off once. A null address cancels it. */
    public async finishExternalApplication(request: string, approved: string | null): Promise<boolean> {
        const reply = await this.channel.callTwo(ShellRequest.finishExternalApplication, request, approved ?? "");
        return reply.status === CoreStatus.ok && this.channel.decodeJson<boolean>(reply.bytes);
    }

    public deliverExternalApplication(offer: ShellExternalApplication): void {
        if (this.onExternalApplication) this.onExternalApplication(offer);
        else void this.finishExternalApplication(offer.request, null);
    }

    /** Forwards external URLs or files launched while Ohm runs. */
    public deliverOpenExternal(urls: readonly string[], stack: readonly string[]): void {
        this.onOpenExternal?.(urls, stack);
    }

    /** Forwards addresses this window opens in new tabs, or keeps them until it listens. */
    public deliverOpenAddresses(urls: readonly string[]): void {
        if (this.openAddressesListener) this.openAddressesListener(urls);
        else this.waitingAddresses.push(...urls);
    }

    /** Forwards update download progress from the shell. */
    public deliverUpdateProgress(received: number, total: number): void {
        this.onUpdateProgress?.(received, total);
    }

    /** Forwards a page's context menu, or closes it at once when no one draws it. */
    public deliverPageMenu(menu: ShellPageMenu): void {
        if (this.onPageMenu) this.onPageMenu(menu);
        else void this.pageMenu(menu.token, null);
    }

    /** Receives a redacted offer already authorized for this window by the host. */
    public deliverLoginOffer(page: string, zoom: number, offer: ShellLoginOffer | null): void {
        this.onLoginOffer?.(page, zoom, offer);
    }

    public deliverReplaceEngineAutofillPage(page: string, empty: boolean): void {
        this.onReplaceEngineAutofillPage?.(page, empty);
    }

    public deliverLoginKey(action: string): void {
        this.onLoginKey?.(action);
    }

    private setFrame(frame: ShellFrame): void {
        this.currentFrame = frame;
        for (const listener of this.frameListeners) listener();
    }

    // #endregion
}
