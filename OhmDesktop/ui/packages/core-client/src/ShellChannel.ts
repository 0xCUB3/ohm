import type { CoreReply } from "./CoreTransport";
import { ShellCloseReason } from "./ShellCloseReason";
import type { ShellNoticeKind } from "./ShellEngineNoticeKind";
import type {
    ShellCallbacks,
    ShellExternalApplication,
    ShellFrame,
    ShellHistorySwipe,
    ShellLinkBounds,
    ShellLinkPull,
    ShellLoginOffer,
    ShellWheel,
} from "./ShellModels";
import { ShellPageMenu } from "./ShellPageMenu";
import type { ShellRequest } from "./ShellRequest";
import { ShellRequestNotSent } from "./ShellRequestNotSent";

// #region Types

interface ChromeWebUiBridge {
    send?: (message: string, args: unknown[]) => void;
}

/** The browser `window` extended with Chromium's WebUI bridge and Ohm shell callbacks. */
export type ShellWindow = Window & ShellCallbacks & { chrome?: ChromeWebUiBridge };

/** The receiver to which `ShellChannel` forwards shell-initiated callbacks. */
export interface ShellHostReceiver {
    deliverChanges(reply: CoreReply): void;
    deliverPresentation(bytes: Uint8Array, linkBounds: ShellLinkBounds | null): void;
    deliverPageZoom(pageId: string, factor: number): void;
    deliverPageZoomStep(pageId: string, zoomIn: boolean): void;
    deliverSidePanelsChanged(): void;
    deliverLinkPull(report: ShellLinkPull): void;
    deliverHistorySwipe(report: ShellHistorySwipe): void;
    deliverLoginOffer(page: string, zoom: number, offer: ShellLoginOffer | null): void;
    deliverReplaceEngineAutofillPage(page: string, empty: boolean): void;
    deliverLoginKey(action: string): void;
    deliverUnavailable(feature: number): void;
    deliverWindowState(state: ShellFrame): void;
    deliverShortcut(command: string): void;
    deliverPageKept(command: string | null): void;
    deliverCloseRequested(
        last: boolean,
        stack: readonly string[],
        pages: readonly string[],
        reason: ShellCloseReason,
    ): void;
    deliverNotice(message: string, kind: ShellNoticeKind): void;
    deliverWheel(wheel: ShellWheel): void;
    deliverExternalApplication(offer: ShellExternalApplication): void;
    deliverOpenExternal(urls: readonly string[], stack: readonly string[]): void;
    deliverOpenAddresses(urls: readonly string[]): void;
    deliverUpdateProgress(received: number, total: number): void;
    deliverPageMenu(menu: ShellPageMenu): void;
}

// #endregion

/**
 * Owns the WebUI `chrome.send("ohmKernel", ...)` channel to Ohm's Chromium
 * browser process: request-id correlation, base64 wire framing, UTF-8/JSON
 * reply decoding, and registration of the host's `window.ohm*` callbacks.
 */
export class ShellChannel {
    // #region Static Variables

    private static readonly chromeProtocol = "chrome:";
    private static readonly messageName = "ohmKernel";
    private static readonly base64ChunkSize = 0x8000;
    private static readonly utf8Decoder = new TextDecoder();

    // #endregion

    // #region Variables

    private readonly host: ShellWindow;
    private readonly pending = new Map<number, (reply: CoreReply) => void>();
    private nextId = 1;

    // #endregion

    // #region Constructors

    /** Creates a channel bound to `host` (the browser's `window` by default). */
    public constructor(host: ShellWindow = window as ShellWindow) {
        this.host = host;
    }

    // #endregion

    // #region Actions - Availability

    /** Whether `host` is running inside Ohm's Chromium WebUI shell. */
    public static isAvailable(host: ShellWindow = window as ShellWindow): boolean {
        return location.protocol === ShellChannel.chromeProtocol && typeof host.chrome?.send === "function";
    }

    // #endregion

    // #region Actions - Binding

    /** Installs the `window.ohm*` callbacks on the host window, forwarding events to `receiver`. */
    public bind(receiver: ShellHostReceiver): void {
        this.host.ohmKernelReply = (id, status, bytes) => {
            const resolve = this.pending.get(id);
            this.pending.delete(id);
            resolve?.({ status, bytes: this.decodeBytes(bytes) });
        };
        this.host.ohmKernelChanges = (status, bytes) =>
            receiver.deliverChanges({ status, bytes: this.decodeBytes(bytes) });
        this.host.ohmEnginePresentation = (bytes, bounds) =>
            receiver.deliverPresentation(this.decodeBytes(bytes), bounds);
        this.host.ohmSidePanelsChanged = () => receiver.deliverSidePanelsChanged();
        this.host.ohmPageZoomChanged = (pageId, factor) => receiver.deliverPageZoom(pageId, factor);
        this.host.ohmPageZoomStep = (pageId, zoomIn) => receiver.deliverPageZoomStep(pageId.toLowerCase(), zoomIn);
        this.host.ohmLinkPull = (report) =>
            receiver.deliverLinkPull({ ...report, pageId: report.pageId.toLowerCase() });
        this.host.ohmHistorySwipe = (pageId, progress, complete) =>
            receiver.deliverHistorySwipe({ pageId: pageId.toLowerCase(), progress, complete });
        this.host.ohmLoginOffer = (page, zoom, offer) =>
            receiver.deliverLoginOffer(page, zoom, JSON.parse(offer) as ShellLoginOffer | null);
        this.host.ohmLoginKey = (action) => receiver.deliverLoginKey(action);
        this.host.ohmReplaceEngineAutofillPage = (page, empty) =>
            receiver.deliverReplaceEngineAutofillPage(page.toLowerCase(), empty);
        this.host.ohmUnavailable = (feature) => receiver.deliverUnavailable(feature);
        this.host.ohmWindowState = (state) => receiver.deliverWindowState(state);
        this.host.ohmShortcut = (command) => receiver.deliverShortcut(command);
        this.host.ohmPageKept = (command) => receiver.deliverPageKept(command || null);
        this.host.ohmCloseRequested = (last, stack, pages, reason) =>
            receiver.deliverCloseRequested(last, stack, pages, ShellCloseReason.named(reason));
        this.host.ohmEngineNotice = (message, kind) => receiver.deliverNotice(message, kind);
        this.host.ohmWheel = (phase, momentumPhase, deltaX, deltaY, x, y, time) =>
            receiver.deliverWheel({ phase, momentumPhase, deltaX, deltaY, x, y, time });
        this.host.ohmExternalApplication = (request, pageId, destination, origin) =>
            receiver.deliverExternalApplication({ request, pageId: pageId.toLowerCase(), destination, origin });
        this.host.ohmOpenExternal = (urls, stack) => receiver.deliverOpenExternal(urls, stack);
        this.host.ohmOpenAddresses = (urls) => receiver.deliverOpenAddresses(urls);
        this.host.ohmUpdateProgress = (received, total) => receiver.deliverUpdateProgress(received, total);
        this.host.ohmPageMenu = (token, page, params, items) =>
            receiver.deliverPageMenu(ShellPageMenu.read(token, page, params, items));
    }

    // #endregion

    // #region Actions - Sending

    /** Sends a shell `request` with no arguments and awaits its reply. */
    public call(request: ShellRequest): Promise<CoreReply> {
        const id = this.nextId++;
        return this.dispatchMessage(id, [id, request.name], request);
    }

    /** Sends a shell `request` with one argument and awaits its reply. */
    public callOne(request: ShellRequest, first: string | boolean, signal?: AbortSignal): Promise<CoreReply> {
        const id = this.nextId++;
        return this.dispatchMessage(id, [id, request.name, first], request, signal);
    }

    /** Sends a shell `request` with two string arguments and awaits its reply. */
    public callTwo(request: ShellRequest, first: string, second: string, signal?: AbortSignal): Promise<CoreReply> {
        const id = this.nextId++;
        return this.dispatchMessage(id, [id, request.name, first, second], request, signal);
    }

    /** Sends a shell `request` with `args` and awaits its reply. */
    public callMany(request: ShellRequest, args: readonly string[], signal?: AbortSignal): Promise<CoreReply> {
        const id = this.nextId++;
        return this.dispatchMessage(id, [id, request.name, ...args], request, signal);
    }

    private dispatchMessage(
        id: number,
        message: unknown[],
        request: ShellRequest,
        signal?: AbortSignal,
    ): Promise<CoreReply> {
        const chrome = this.host.chrome;
        const send = chrome?.send;
        if (!chrome || typeof send !== "function") {
            return Promise.reject(new ShellRequestNotSent(request));
        }
        return new Promise<CoreReply>((resolve, reject) => {
            signal?.throwIfAborted();
            const abort = (): void => {
                this.pending.delete(id);
                reject(signal?.reason);
            };
            signal?.addEventListener("abort", abort, { once: true });
            this.pending.set(id, (reply) => {
                signal?.removeEventListener("abort", abort);
                resolve(reply);
            });
            try {
                send.call(chrome, ShellChannel.messageName, message);
            } catch (error) {
                this.pending.delete(id);
                signal?.removeEventListener("abort", abort);
                reject(new ShellRequestNotSent(request, error));
            }
        });
    }

    // #endregion

    // #region Actions - Encoding

    /** Base64-encodes binary contract bytes for WebUI transport. */
    public encodeBytes(bytes: Uint8Array): string {
        let text = "";
        for (let start = 0; start < bytes.length; start += ShellChannel.base64ChunkSize) {
            text += String.fromCharCode(...bytes.subarray(start, start + ShellChannel.base64ChunkSize));
        }
        return btoa(text);
    }

    /** Base64-decodes a WebUI string into raw binary contract bytes. */
    public decodeBytes(text: string): Uint8Array {
        const binary = atob(text);
        const bytes = new Uint8Array(binary.length);
        for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index);
        return bytes;
    }

    /** Decodes UTF-8 reply bytes into a string. */
    public decodeText(bytes: Uint8Array): string {
        return ShellChannel.utf8Decoder.decode(bytes);
    }

    /** Decodes UTF-8 JSON reply bytes into a typed payload. */
    public decodeJson<T>(bytes: Uint8Array): T {
        return JSON.parse(this.decodeText(bytes)) as T;
    }

    // #endregion
}
