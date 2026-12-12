import {
    NavigationCommitted,
    NavigationError,
    NavigationFailed,
    NavigationFinished,
    NavigationStarted,
    PageCreated,
    PageMediaActivity,
    PageMixedContent,
    PageStateChanged,
} from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

import type { ComparisonGuests } from "./ComparisonGuests";

// #region Types

/** What the comparison host tells with an event: the page, and the address, title or answer that goes with it. */
export interface HeardGuestEvent {
    readonly pageId: string;
    readonly value: string;
    readonly title: string;
    readonly sameDocument: boolean;
}

// #endregion

/**
 * What the isolated Mac comparison host tells of its guests, by the name it
 * sends: an erasure finishing, or something that happened to a page's guest,
 * which each reports to the core as an engine does. A page event means
 * nothing once the guest's page has gone.
 */
export class ComparisonGuestEvent {
    // #region Static Variables

    /** How the host says an erasure did what it was asked. */
    private static readonly confirmed = "true";

    /** The scheme of an address whose connection is encrypted, as the host spells it. */
    private static readonly secureScheme = "https:";

    public static readonly erased = new ComparisonGuestEvent("erased", (guests, heard) =>
        guests.erased(heard.pageId, heard.value === ComparisonGuestEvent.confirmed),
    );

    public static readonly closed = ComparisonGuestEvent.ofPage("closed", (guests, heard, engine) =>
        guests.closed(heard.pageId, engine),
    );

    public static readonly escape = ComparisonGuestEvent.ofPage("escape", (guests, heard) =>
        guests.pressEscape(heard.pageId),
    );

    public static readonly created = ComparisonGuestEvent.ofPage("created", (guests, heard, engine) => {
        guests.surfaces.set(heard.pageId, heard.value);
        void engine.report(PageCreated({ pageId: heard.pageId }));
    });

    public static readonly painted = ComparisonGuestEvent.ofPage("painted", (guests, heard) =>
        guests.painted.add(heard.pageId),
    );

    public static readonly unsupported = ComparisonGuestEvent.ofPage("unsupported", (_guests, heard, engine) => {
        void engine.report(
            NavigationFailed({
                pageId: heard.pageId,
                failure: {
                    error: NavigationError.unsupportedAddress,
                    url: heard.value,
                    replacedDocument: false,
                    domain: "OhmComparison",
                    code: 0n,
                },
            }),
        );
    });

    public static readonly started = ComparisonGuestEvent.ofPage("started", (_guests, heard, engine) => {
        void engine.report(
            NavigationStarted({ pageId: heard.pageId, url: heard.value, sameDocument: heard.sameDocument }),
        );
    });

    public static readonly committed = ComparisonGuestEvent.ofPage("committed", (guests, heard, engine) => {
        guests.committed.add(heard.pageId);
        void engine.report(
            NavigationCommitted({ pageId: heard.pageId, url: heard.value, sameDocument: heard.sameDocument }),
        );
    });

    public static readonly finished = ComparisonGuestEvent.ofPage("finished", (_guests, heard, engine) => {
        const { pageId, value: url, title } = heard;
        void engine.report(
            PageStateChanged({
                pageId,
                snapshot: {
                    url,
                    pendingUrl: null,
                    title,
                    isLoading: false,
                    security: {
                        cryptographicScheme: url.startsWith(ComparisonGuestEvent.secureScheme),
                        connectionJudged: false,
                        certificateError: false,
                        engineWarns: false,
                        mixedContent: PageMixedContent.None,
                        maliciousContent: false,
                        errorPage: false,
                    },
                    media: PageMediaActivity.None,
                },
            }),
        );
        void engine.report(NavigationFinished({ pageId, url, title }));
    });

    public static readonly all: readonly ComparisonGuestEvent[] = [
        ComparisonGuestEvent.erased,
        ComparisonGuestEvent.closed,
        ComparisonGuestEvent.escape,
        ComparisonGuestEvent.created,
        ComparisonGuestEvent.painted,
        ComparisonGuestEvent.unsupported,
        ComparisonGuestEvent.started,
        ComparisonGuestEvent.committed,
        ComparisonGuestEvent.finished,
    ];

    // #endregion

    // #region Variables

    /** The name the host sends the event by. */
    public readonly name: string;

    private readonly happens: (guests: ComparisonGuests, heard: HeardGuestEvent) => void;

    // #endregion

    // #region Constructors

    private constructor(name: string, happens: (guests: ComparisonGuests, heard: HeardGuestEvent) => void) {
        this.name = name;
        this.happens = happens;
    }

    // #endregion

    // #region Actions - Events

    /** The event the host names `name`, if the interface knows it. */
    public static named(name: string): ComparisonGuestEvent | undefined {
        return ComparisonGuestEvent.all.find((event) => event.name === name);
    }

    /** An event of a page's guest, which happens only while the binding that reports the page has it. */
    private static ofPage(
        name: string,
        happens: (guests: ComparisonGuests, heard: HeardGuestEvent, engine: RegisteredEngine) => void,
    ): ComparisonGuestEvent {
        return new ComparisonGuestEvent(name, (guests, heard) => {
            const engine = guests.engineOf(heard.pageId);
            if (engine) happens(guests, heard, engine);
        });
    }

    /** Does what the event does to `guests`, as the host told of it. */
    public happen(guests: ComparisonGuests, heard: HeardGuestEvent): void {
        this.happens(guests, heard);
    }

    // #endregion
}
